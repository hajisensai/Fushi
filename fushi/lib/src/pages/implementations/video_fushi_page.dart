import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/restricted/downloads_ui_feature.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';
import 'package:fushi/src/utils/cover_image.dart' show resizedFileImage;
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiHeightReporter;
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/media/video/disc/disc_angle.dart'
    show discAngleBaseMemberPath;
import 'package:fushi_engine/media/video/bluray/bluray_source.dart'
    show isBlurayPlaylistPath;
import 'package:fushi_engine/media/video/bluray/bluray_remote_title.dart';
import 'package:fushi_engine/media/video/bluray/bluray_library_title.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/media/video/dvd/dvd_library_title.dart'
    show ensureDvdTitleInLibrary;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show isDvdTitlePath;
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/media/playback_route_marks.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/media/video/backend/video_playback_backend.dart';
import 'package:fushi/src/media/video/backend/video_subtitle_source_provider.dart';
import 'package:fushi/src/media/video/video_subtitle_attach.dart'
    show
        ImportedVideoSubtitle,
        importVideoSubtitleCopy,
        videoSubtitleStorageKey;
import 'package:fushi/src/media/video/backend/video_subtitle_store.dart';
import 'package:fushi/src/media/video/bluray_disc_menu_input.dart';
import 'package:fushi/src/media/video/bluray_disc_menu_bar.dart';
import 'package:fushi/src/media/video/bluray_disc_menu_focus_host.dart';
import 'package:fushi/src/media/video/player_decoded_subtitle_cues.dart'
    show buildPlayerDecodedCue;
import 'package:fushi/src/media/video/disc/disc_session_controls.dart';
import 'package:fushi/src/media/video/disc/disc_session_remote.dart';
import 'package:fushi/src/media/video/disc/remote_disc_menu_source.dart';
import 'package:fushi/src/media/video/bluray_disc_track_selection.dart';
import 'package:fushi/src/media/video/video_disc_menu.dart';
import 'package:fushi/src/media/video/video_specs_display.dart'
    show formatBitrate;
import 'package:fushi/src/media/video/bluray_java_runtime.dart';
import 'package:fushi_engine/media/video/bluray/bluray_menu_info.dart';
import 'package:file_picker/file_picker.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi/src/anki/source_review_navigation.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/misc/collection_exporter.dart';
import 'package:fushi/src/utils/own_route_exit.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:window_manager/window_manager.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/anki/mined_state_signal.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/advanced_mining/video_advanced_mining.dart';
import 'package:fushi/src/mining/pending_mine_overwrites.dart';
import 'package:fushi/src/mining/untimed_sentence_audio.dart';
import 'package:fushi/src/mining/untimed_voice_detector.dart';
import 'package:fushi/src/mining/mining_playback_volume_gain.dart'
    show videoMiningClipGainDb;
import 'package:fushi/src/mining/mining_image_mode_target.dart'
    show probeSynchronizedClipSupport;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart'
    show padSentenceRange;
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/favorites/favorite_lookup_context.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_host.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_model.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_view.dart';
import 'package:fushi/src/media/video/video_subtitle_mining_card.dart';
import 'package:fushi/src/pages/implementations/video_subtitle_mine_preview.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_engine/media/tracking/remote_anime_link.dart'
    show RemoteAnimeEpisode;
import 'package:fushi/src/pages/implementations/fushi_web_browser_page.dart'
    show fushiWebBrowserRoute;
import 'package:fushi/src/web_adblock/web_adblock_service.dart'
    show WebAdblockService, webAdblockServiceProvider;
import 'package:fushi/src/pages/implementations/video_loading_overlay.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_card.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_stack.dart';
import 'package:fushi/src/utils/misc/notice_placement.dart';
// 只取语义枚举与调色板：视频页的通知一律走左上角 _showOsd，不得用 FushiToast
// （BUG-931 有守卫），故刻意不 import 整套 toast API。
import 'package:fushi/src/anki/mine_failure_notice.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart' show FushiToastCapsule;
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi/src/media/drag_drop/drop_decision.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_page.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/video/video_pause_ocr_scope.dart';
import 'package:fushi/src/media/manga/ocr/ocr_llm_default_consent.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart';
import 'package:fushi/src/media/video/graphic_subtitle_ocr.dart';
import 'package:fushi/src/media/video/graphic_subtitle_track_ocr.dart';
import 'package:fushi/src/media/video/video_graphic_subtitle_obscure_layer.dart';
import 'package:fushi/src/media/video/video_graphic_subtitle_ocr_overlay.dart';
import 'package:fushi/src/media/video/video_graphic_subtitle_ocr_progress.dart';
import 'package:fushi/src/media/video/video_subtitle_restore_plan.dart';
import 'package:fushi/src/media/media_cover_source.dart';
import 'package:fushi/src/media/video/dandanplay_client.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_route_failover.dart'
    show
        isInterruptedStreamEnd,
        kInterruptedStreamReconnectMinProgressMs,
        shouldReconnectInterruptedStream;
import 'package:fushi_engine/media/video/media_server/media_server_route_failover.dart'
    show MediaServerStreamInterrupted;
import 'package:fushi/src/media/video/media_server/media_server_library.dart';
import 'package:fushi/src/media/favorites/favorite_video_origin.dart';
import 'package:fushi/src/sync/remote_library_cache.dart'
    show remoteLibraryCacheProvider;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart'
    show libraryVideoFullHash;
import 'package:fushi_engine/media/video/video_source_fingerprint.dart';
import 'package:fushi/src/media/video/danmaku_manual_match_panel.dart';
import 'package:fushi/src/media/source_library/source_stream_headers.dart';
import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/video/remote_client_teardown.dart';
import 'package:fushi/src/media/video/seek_tracker.dart'
    show SeekRequest, SeekSettlement;
import 'package:fushi/src/media/video/source_review_remote_report_gate.dart';
import 'package:fushi/src/media/video/stream_url_resolver.dart';
import 'package:fushi/src/media/video/stream_video_launch.dart';
import 'package:fushi/src/media/video/stream_book_episodes.dart';
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkStreamUrl, isStrmPath;
import 'package:fushi_engine/media/video/youtube_playlist.dart'
    show YoutubePlaylistEntry;
import 'package:fushi/src/web_browser/features/play_in_fushi/youtube_watch_page.dart'
    show youtubeWatchPlaylistIdOf;
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart'
    show MangaAiOcrContext, MangaAiOcrRefiner, MangaAiOcrSource;
import 'package:fushi_engine/media/video/bluray/bluray_encryption.dart'
    show BlurayEncryptedStreamException;
import 'package:fushi_engine/media/video/bluray/bluray_stream_decryption.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:collection/collection.dart' show IterableExtension;
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile, AsrLanguage;
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart'
    show
        AudiobookTranscribeCancelToken,
        AudiobookTranscribeCancelled,
        AudiobookTranscribeJob,
        AudiobookTranscribeJobPhase;
import 'package:fushi/src/asr_host/asr_ai_hosts.dart' show appAsrProofreadHost;
import 'package:fushi/src/asr_host/asr_host.dart'
    show createAsrTranscriptionService, isAsrSupported;
import 'package:fushi/src/media/audiobook/asr_transcribe_sheet.dart'
    show showAsrTranscribeSheet;
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart'
    show
        AppVideoSubtitleJob,
        AppVideoSubtitleJobStatus,
        defaultVideoSubtitleJobsRoot,
        AppVideoSubtitleService,
        AppVideoSubtitleTarget,
        AppVideoSubtitleTargetNotFound;
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service_entry.dart'
    show appVideoSubtitleService;
import 'package:fushi/src/media/video/subtitle/video_subtitle_pipeline_gate.dart'
    show canRunLocalVideoSubtitlePipeline, localVideoSubtitlePipelineMediaPath;
import 'package:fushi/src/media/video/subtitle/video_stream_subtitle_audio.dart'
    show
        StreamAlignAudioInput,
        VideoStreamSubtitleAudioInput,
        VideoStreamSubtitleAudioStaging,
        VideoStreamSubtitleAudioUnavailable,
        appVideoStreamSubtitleAudioStager,
        currentVideoStreamSubtitleAudio,
        resolveStreamAlignAudioInput,
        videoStreamSubtitleAudioAvailable,
        videoStreamSubtitleAudioKey,
        videoStreamSubtitleExportDirUnder,
        videoStreamSubtitleFrameSource;
import 'package:fushi/src/media/video/subtitle/subtitle_generate_link.dart'
    show VideoSubtitleGenerateLaunch;
import 'package:fushi/src/media/video/subtitle/video_stream_subtitle_audio_panel.dart'
    show VideoStreamSubtitleAudioPanel;
import 'package:fushi/src/media/video/subtitle/subtitle_edit_export.dart'
    show saveSubtitleSrt, subtitleTimelineToSrt;
import 'package:fushi/src/media/video/subtitle/video_subtitle_studio_page.dart'
    show
        VideoSubtitleStudioActions,
        VideoSubtitleStudioAiReference,
        VideoSubtitleStudioFramesProblem,
        VideoSubtitleStudioNotice,
        VideoSubtitleStudioPlayback,
        VideoSubtitleStudioReference,
        VideoSubtitleStudioTask,
        openVideoSubtitleStudioPage,
        videoSubtitleStudioEvidenceTrack;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart'
    show SubtitleEvidenceTrack;
import 'package:fushi_engine/media/video/subtitle/bilingual_subtitle_split.dart'
    show
        BilingualSplitResult,
        SubtitleTextCue,
        extractJapaneseFromBilingual,
        subtitleTextCuesToSrt;
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart'
    show SubtitleContentLanguage, detectSubtitleContentLanguage;
import 'package:fushi_engine/utils/misc/safe_file_name.dart'
    show safeWindowsFileName;
import 'package:fushi/src/media/video/subtitle/video_subtitle_generate_sheet.dart'
    show
        PrefsRepoVideoSubtitleGeneratePrefs,
        VideoSubtitleGenerateSheet,
        VideoSubtitleInAppTranscribe,
        confirmVideoSubtitleAiFrames,
        showVideoSubtitleGenerateSheet,
        videoSubtitleEpisodeStatusLabel;
import 'package:fushi/src/pages/implementations/ai_settings_route.dart'
    show pushAiSettingsPage;
import 'package:fushi/src/media/video/subtitle/remote_video_subtitle_service.dart'
    show
        RemoteVideoSubtitleEpisode,
        RemoteVideoSubtitleEpisodeProgress,
        RemoteVideoSubtitleJob,
        RemoteVideoSubtitleJobStatus,
        RemoteVideoSubtitleService,
        RemoteVideoSubtitleTarget,
        appRemoteVideoSubtitleService;
import 'package:fushi/src/media/video/subtitle/remote_video_subtitle_sheet.dart'
    show
        RemoteVideoSubtitleSheet,
        remoteVideoSubtitleEpisodeResultLabel,
        showRemoteVideoSubtitleSheet;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show VideoSubtitleEpisodeResult;
import 'package:fushi/src/media/audiobook/audiobook_auto_transcribe.dart'
    show AppAudiobookTranscriber;
import 'package:fushi/src/media/video/subtitle_cue_editor.dart';
import 'package:fushi/src/media/video/subtitle_embedded_fonts.dart';
import 'package:fushi/src/media/video/subtitle_retiming_service.dart';
import 'package:fushi/src/media/video/video_display_claim.dart';
import 'package:fushi/src/media/video/video_episode_start_policy.dart';
import 'package:fushi/src/media/async_file_existence_cache.dart'
    show AsyncFileExistenceCache;
import 'package:fushi/src/media/video/metadata/video_metadata_image_provider.dart'
    show videoFileEpisodeStillImage, videoPanelEpisodeThumbCandidates;
import 'package:fushi/src/media/video/video_cover_meta_loader.dart';
import 'package:fushi/src/media/video/video_home_layout.dart'
    show VideoFileEpisodeStills;
import 'package:fushi/src/media/video/video_library_scrape_maps.dart'
    show videoFileEpisodeStillsByBook;
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOriginDisplay;
import 'package:fushi/src/media/video/video_exit_flush.dart';
import 'package:fushi/src/media/video/video_study_clock_cover.dart';
import 'package:fushi/src/media/video/video_study_accrual_arbiter.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/media/video/video_subtitle_pick_origin.dart';
import 'package:fushi/src/second_screen/companion/companion_lookup_routing.dart';
import 'package:fushi/src/second_screen/companion/modules/video_companion_hook.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_mode.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_target.dart';
import 'package:fushi/src/media/video/video_remote_binding_support.dart';
import 'package:fushi/src/media/video/video_ocr_cli_consent.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/media/video/video_initial_fullscreen_gate.dart';
import 'package:fushi/src/media/video/video_control_bar.dart';
import 'package:fushi/src/media/video/video_top_bar_slots.dart';
import 'package:fushi_engine/media/collections/collection_season_groups.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/iptv/iptv_channel_lineup.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/iptv_unavailable_channels.dart';
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/media/video/separated_audio_load_guard.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/session/video_quality_lock.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart'
    show
        WebVideoPlaybackState,
        WebVideoSeekDone,
        WebVideoSiteTrack,
        WebVideoTrack,
        kWebVideoLiveTrackLang,
        pickWebVideoSiteTrackForLanguage,
        shouldOpenInWebVideoPlayer;
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart'
    show setFushiPageRouteTransparent;
import 'package:fushi/src/media/video/underlay_composition.dart'
    show
        acquireUnderlayComposition,
        releaseUnderlayComposition,
        underlayCompositionSupported;
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/media/video/web_mine_return_state.dart';
import 'package:fushi/src/media/video/web_video_resume.dart';
import 'package:fushi/src/media/video/web_video_hosting.dart'
    show WebVideoHosting, WebVideoLookupRequest;
import 'package:fushi/src/media/video/web_video_hosting_default.dart';
import 'package:fushi/src/media/video/netflix_metadata.dart';
import 'package:fushi/src/media/video/web_video_platform_player.dart';
import 'package:fushi/src/media/video/web_video_track_selection.dart';
import 'package:fushi/src/media/video/web_video_session.dart';
import 'package:fushi/src/media/video/web_video_capture_stats.dart';
import 'package:fushi/src/media/video/web_video_mode_chip.dart';
import 'package:fushi/src/media/video/video_web_playback_mode_panel.dart'
    show VideoWebPlaybackModeHost;
import 'package:fushi/src/media/video/web_video_shaders.dart'
    show
        applyWebVideoShaders,
        kWebVideoShaderTierPrefKey,
        loadWebVideoShaderTexts,
        webVideoShaderTierFromPref;
import 'package:fushi/src/mining/galgame_audio_source.dart'
    show LoopbackGalAudioSource;
import 'package:fushi/src/media/video/web_video_subtitle_media.dart'
    show
        kWebVideoGeneratedTrackLang,
        webVideoGeneratedSubtitleLanguage,
        webVideoGeneratedTrackKey,
        webVideoSubtitleFrameInput,
        webVideoSubtitlePipelineAvailable;
import 'package:fushi/src/media/video/web_video_subtitle_generation.dart'
    show
        WebVideoSubtitleEpisode,
        startWebVideoSubtitleAudio,
        webVideoSubtitleJobEpisode,
        webVideoSubtitlePageUrl,
        webVideoSubtitleTarget;
import 'package:fushi/src/media/video/subtitle/video_stream_subtitle_audio_dialog.dart'
    show stageVideoStreamSubtitleAudioWithDialog;
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show RemoteMineResult;
import 'package:fushi/src/media/video/web_video_browser_return.dart';
import 'package:fushi/src/media/video/web_video_return_bar.dart';
import 'package:fushi/src/media/video/web_video_surface_layers.dart';
import 'package:fushi/src/media/video/web_video_series_collection.dart';
import 'package:fushi/src/media/video/web_video_sites.dart';
import 'package:fushi/src/media/video/youtube_range_relay.dart'
    show relayYoutubeStreamUrl;
import 'package:fushi/src/pages/implementations/web_video_fushi_page.dart'
    show WebVideoFushiPage;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show
        YoutubeCaptionTrack,
        resolveYoutubeCaptionTracks,
        resolveYoutubeCaptionCues,
        pickBestYoutubeCaptionTrack,
        // BUG-1289：字幕轨选择器的显示标签合成（可读语言名 + ASR/翻译标注）。
        youtubeCaptionTrackLabel,
        YoutubeVariantSet,
        YoutubeVideoVariant,
        isYoutubeUrl,
        youtubeVideoIdOrNull,
        YoutubeManifestException;
import 'package:fushi_engine/media/video/youtube_live_chat_replay.dart'
    show
        YoutubeChatMessage,
        YoutubeChatReplayAbsent,
        YoutubeChatReplayAvailable,
        YoutubeChatReplayProbe,
        YoutubeChatReplayProbeFailed,
        probeYoutubeChatReplay;
import 'package:fushi/src/media/video/video_live_chat_panel.dart';
import 'package:fushi/src/media/video/video_live_chat_replay.dart';
import 'package:fushi/src/media/video/video_resource_check.dart';
import 'package:fushi/src/media/video/video_long_press_speed_badge.dart';
import 'package:fushi/src/media/video/video_long_press_session_detector.dart';
import 'package:fushi/src/media/video/video_double_tap_center_action.dart';
import 'package:fushi/src/media/video/video_double_tap_zone.dart';
import 'package:fushi/src/media/video/bilingual_cue_split.dart';
import 'package:fushi/src/media/video/video_bilingual_split_row.dart';
import 'package:fushi_engine/media/video/subtitle/bilingual_line_layout.dart'
    show BilingualLineLayout;
import 'package:fushi/src/media/video/video_horizontal_seek_gesture.dart';
import 'package:fushi/src/media/video/video_seek_indicator_label.dart';
import 'package:fushi_engine/media/video/series_playback_prefs.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/media/video/video_path_migration.dart'
    show MovedMediaFiles;
import 'package:fushi/src/media/video/video_chrome_colors.dart';
import 'package:fushi/src/media/video/video_chrome_hit_test.dart';
import 'package:fushi/src/media/video/video_current_line_copy.dart';
import 'package:fushi/src/media/video/video_mining_text.dart';
import 'package:fushi/src/media/video/video_simultaneous_cues.dart';
import 'package:fushi/src/media/video/web_video_mine_snapshot.dart';
import 'package:fushi/src/media/video/video_loop_cue_badge.dart';
import 'package:fushi/src/media/video/video_mine_queue_badge.dart';
import 'package:fushi/src/media/video/video_apple_chrome.dart';
import 'package:fushi/src/media/video/video_apple_chrome_bar.dart';
import 'package:fushi/src/media/video/video_apple_chrome_plan.dart';
import 'package:fushi/src/media/video/video_apple_seek_glyph.dart';
import 'package:fushi/src/media/video/video_m3e_chrome.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/media/video/video_control_item_presentation.dart';
import 'package:fushi/src/media/video/video_custom_action_bindings.dart';
import 'package:fushi/src/media/video/video_custom_action_picker.dart';
import 'package:fushi/src/media/video/video_control_layout_edit_overlay.dart';
import 'package:fushi/src/media/video/video_control_popover_hover_dismiss.dart';
import 'package:fushi/src/media/video/video_control_popover_placement.dart';
import 'package:fushi/src/media/video/video_controls_density.dart';
import 'package:fushi/src/media/video/video_push_aside_column.dart';
import 'package:fushi/src/media/video/video_tabletop_panel.dart';
import 'package:fushi/src/utils/adaptive/fushi_tabletop_split.dart';
import 'package:fushi/src/media/video/video_controls_focus_gate.dart';
import 'package:fushi/src/media/video/video_controls_theme_pair.dart';
import 'package:fushi/src/media/video/video_slim_progress_bar.dart';
import 'package:fushi/src/platform/desktop/desktop_mini_window_mode.dart';
import 'package:fushi/src/platform/mobile/android_picture_in_picture.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/floating_ball/floating_ball_lane.dart';
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi/src/reader/reader_caret_scripts.dart'
    show PopupCaretLanding;
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderHeaderAction, ReaderPanelSwitcher, readerSideSheetWidth;
import 'package:fushi/src/media/video/video_danmaku_controller.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_danmaku_overlay.dart';
import 'package:fushi/src/media/video/video_backing_render_size.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoEpisodeToken;
import 'package:fushi/src/media/video/video_immersive_control_layout.dart';
import 'package:fushi/src/media/video/video_immersive_mode.dart';
import 'package:fushi/src/media/video/video_playlist_order.dart';
import 'package:fushi/src/media/video/video_lua_script_manager.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart';
import 'package:fushi/src/media/video/audio_track_choice_commit.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_graphic_subtitle_regions.dart'
    show
        GraphicSubtitleTrackExtractionHub,
        GraphicSubtitleTrackLease,
        GraphicSubtitleTrackExtractOutcome;
import 'package:fushi/src/media/video/video_background_media_session.dart';
import 'package:fushi/src/media/video/cover_ui/video_specs_panel.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/media/video/video_screenshot_compose.dart';
import 'package:fushi/src/media/video/video_screenshot_destination.dart';
import 'package:fushi/src/media/video/video_screenshot_filename.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/utils/misc/clipboard_image.dart';
import 'package:fushi/src/platform/desktop/window_fullscreen_lease.dart';
import 'package:fushi/src/focus/page_focus_ownership.dart';
import 'package:fushi/src/focus/panel_focus_scope.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';
// TODO-1342：视频播放器手柄映射。GamepadButtonIntent（桌面轮询派发）+ GamepadButton
// （原生按键归一）+ ShortcutAction/ShortcutScope（video 作用域绑定解析）。
import 'package:fushi/src/shortcuts/dictionary_caret_controller.dart'
    show CaretSurface, DictionaryCaretController, DictionaryCaretHost;
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show
        GamepadButtonIntent,
        GamepadButtonReleaseIntent,
        GamepadLongPressIntent,
        focusedEditableText,
        resolveSurfaceGamepadButton;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show
        GamepadButton,
        InputBinding,
        activeModifierKeys,
        domMouseButtonFromPointerButtons;
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show
        dispatchClaimedMouseAction,
        mouseBindingRepeatsWhileHeld,
        resolveMouseBindingAction;
import 'package:fushi/src/shortcuts/reader_caret_router.dart'
    show CaretAction, ReaderCaretRouter;
import 'package:fushi/src/shortcuts/window_fullscreen_hosts.dart'
    show WindowFullscreenHost, WindowFullscreenHostPageRoute;
import 'package:fushi/src/shortcuts/shortcut_action.dart'
    show ShortcutAction, ShortcutScope;
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show runDictionaryPopupShortcut;
import 'package:fushi/src/shortcuts/shortcut_labels.dart'
    show ShortcutActionLabel;
import 'package:fushi/src/media/video/video_foreground_layers.dart'
    show VideoForegroundLayer, topVideoForegroundLayer;
import 'package:fushi/src/media/video/video_shader_manager.dart';
import 'package:fushi/src/media/video/video_shader_tier.dart';
import 'package:fushi/src/media/video/video_chapter_panel.dart';
import 'package:fushi/src/media/video/video_navigation_panel.dart';
import 'package:fushi/src/media/video/audio_energy_probe.dart';
import 'package:fushi/src/media/video/waveform_envelope_cache.dart';
import 'package:fushi/src/media/video/subtitle_auto_align.dart';
import 'package:fushi/src/media/video/subtitle_waveform_align_panel.dart';
import 'package:fushi/src/media/video/subtitle_waveform_segments.dart';
import 'package:fushi/src/media/shared/controller_lookup_steps.dart';
import 'package:fushi/src/media/video/subtitle_word_sweep.dart';
import 'package:fushi/src/media/video/video_chapter_markers.dart';
import 'package:fushi/src/media/links/theme_song/theme_song_detector.dart';
import 'package:fushi/src/media/links/theme_song/theme_song_plan.dart';
import 'package:fushi/src/media/video/theme_song/video_theme_song_tracker.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show adoptPickedVideoCopy, isLocalVideoFilePath;
import 'package:fushi_engine/media/video/video_clip_exporter.dart';
import 'package:fushi_engine/media/video/video_clip_subtitle.dart';
import 'package:fushi_engine/media/video/video_clip_subtitle_burn.dart';
import 'package:fushi/src/media/video/video_clip_subtitle_image.dart';
import 'package:fushi/src/media/video/video_episode_panel.dart';
import 'package:fushi/src/media/video/video_orientation_policy.dart';
import 'package:fushi/src/media/video/video_portrait_layout.dart';
import 'package:fushi/src/media/video/video_fullscreen_back_scope.dart';
import 'package:fushi/src/media/video/video_side_panel.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/media/video/video_subtitle_track_section.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show
        kVideoBilingualSplitPref,
        kVideoPrimarySubtitleSectionExpandedPref,
        kVideoSecondarySubtitleSectionExpandedPref;
import 'package:fushi/src/media/video/video_thumbnail_preview_controller.dart';
import 'package:fushi/src/media/video/video_thumbnail_preview_overlay.dart';
import 'package:fushi/src/media/video/video_episode_axis_source.dart';
import 'package:fushi/src/media/video/video_unattended_open_gate.dart';
import 'package:fushi/src/media/video/video_watch_tracker.dart';
import 'package:fushi/src/media/video/remote_video_resume.dart';
import 'package:fushi/src/media/video/subtitle/remote_online_subtitle_search.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_search_seed.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_folder_memory.dart';
import 'package:fushi/src/pages/implementations/subtitle_workbench_page.dart';
import 'package:fushi/src/media/video/video_quality_menu.dart';
import 'package:fushi/src/media/video/video_quick_settings_host.dart';
import 'package:fushi/src/media/video/video_quick_settings_sheet.dart';
// 前缀：fushi_engine 的文件名解析器也导出了一个 VideoGroup。
import 'package:fushi/src/settings/settings_destination.dart'
    as settings_dest
    show VideoGroup;
import 'package:fushi/src/media/video/video_subtitle_sync_row.dart'
    show VideoSubtitleSyncRow;
import 'package:fushi/src/media/video/video_top_float_bar_layer.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart';
import 'package:fushi/src/media/video/video_subtitle_jump_panel.dart';
import 'package:fushi/src/media/video/subtitle_text_override.dart';
import 'package:fushi/src/media/video/subtitle_touch_lookup.dart';
import 'package:fushi/src/media/video/subtitle_track_pick.dart';
import 'package:fushi/src/media/video/video_jump_history.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';
import 'package:fushi/src/media/video/video_subtitle_mask.dart';
import 'package:fushi/src/media/video/video_subtitle_mask_config.dart';
import 'package:fushi/src/media/video/smart_subtitle_mask_sampler.dart';
import 'package:fushi/src/ocr/local_screen_ocr.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart'
    show createMangaOcrService, mangaOcrModelDownloadsProvider;
import 'package:fushi/src/media/manga/ocr/manga_ocr_model_downloads.dart';
import 'package:fushi/src/utils/derived_value_listenable.dart';
import 'package:fushi_engine/asr/asr_transcript_proofreader.dart'
    show kSpeechSubtitleFilePrefix;
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_engine/media/video/video_subtitle_inherit.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/image_subtitle_transcript.dart'
    show ImageSubtitleTranscript, kImageSubtitleFilePrefix;
import 'package:fushi_engine/media/video/subtitle/srt_writer.dart'
    show SrtBlock;
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_detection.dart'
    show isSpeechSubtitleFile;
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_origin.dart'
    show recordSpeechSubtitleFile, recordSpeechSubtitleText;
import 'package:fushi_engine/media/video/subtitle/subtitle_alignment_backup.dart';
import 'package:fushi_engine/media/video/subtitle/library_video_subtitle_backfill.dart'
    show LibrarySubtitleSeasonFacts, librarySubtitleSeasonFacts;
import 'package:fushi_engine/media/video/subtitle/subtitle_directory_match.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_source_season.dart'
    show VideoSubtitleTerms, videoSubtitleTerms, videoSubtitleTermsOfTitle;
import 'package:fushi_asr_subtitles/asr_subtitles.dart'
    show SubtitleSyncDecision, SubtitleSyncDecisionKind;
import 'package:fushi_engine/media/video/video_duration_probe.dart'
    show probeVideoDurationMs;
import 'package:fushi/src/media/video/video_top_chrome_follower.dart';
import 'package:fushi/src/media/video/video_volume_overlays.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/diagnostics/video_frame_timing_probe.dart';
import 'package:fushi/src/lookup/lookup_match_measure.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarProvider, activeStatCalendarReader;
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_source_playback.dart';
import 'package:fushi/src/presence/presence_work_links.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/models/content_font_chain.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/prefs_core_access.dart'
    show PrefKeysListenable;
import 'package:fushi/src/profile/book_profile_context.dart'
    show resolveVideoProfileContext;
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/profile/combo/work_combo_panel.dart'
    show showWorkComboDialog, workComboToolbarItem;
import 'package:fushi/src/pages/implementations/profile_management_page.dart'
    show askWorkComboSaveAsName;
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show PopupHeaderButton;
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart'
    show writeDictionaryMediaCache;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show
        AdvancedMineFields,
        MinePopupResult,
        DictionaryPopupRealmKeyWebView,
        DictionaryPopupWebViewState,
        PopupSentenceBridge,
        QueuedOverwriteReply,
        QueuedOverwriteSettled;
import 'package:fushi/src/pages/implementations/stat_activity.dart';
import 'package:fushi/src/pages/implementations/statistics_center_page.dart';
import 'package:fushi/src/reader/reader_statistics_sheet.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi/src/stats/study_clock_run_gate.dart';
import 'package:fushi/src/stats/study_cover_tracker.dart'
    show studyClockRouteSettings;
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi/src/sync/interconnect_adaptive_quality.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/sync/interconnect_playback_position_sync.dart';
import 'package:fushi/src/sync/video_remote_host.dart';
import 'package:fushi_engine/sync/video_remote_service.dart'
    show VideoRemoteException, videoRemoteFavoriteSourceUnavailable;
import 'package:fushi/src/sync/sync_backend.dart'
    show SyncAuthError, SyncPeerUnreachableError;
import 'package:fushi/src/sync/sync_error_messages.dart'
    show friendlySyncAuthFailure;
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi/src/mining/video_mine_queue.dart';
import 'package:fushi/src/mining/video_online_mining_mode.dart';
import 'package:fushi/src/mining/web_mine_idle.dart' show WebMineIdleScheduler;
import 'package:fushi/src/mining/web_mine_queue_store.dart'
    show WebMineQueueStore, decodeWebMineFields;
import 'package:fushi/src/media/video/video_mine_queue_dialog.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/mining/sentence_audio_source.dart';
import 'package:fushi/src/mining/sentence_audio_source_text.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptivePageRoute;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiSkinStyle, FushiSkinSwitch, fushiStyleBySkin;
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show
        FushiFloatingTopBar,
        FushiToolbarButton,
        fushiBackToolbarItem,
        FushiToolbarItem,
        fushiFloatingToolbarPalette,
        kFushiFloatingToolbarEdgeMargin;
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiChoiceOption, showFushiChoiceDialog, showFushiTextInputDialog;
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/platform/screen_brightness_controller.dart';
import 'package:fushi/src/platform/sensor_housing_edge.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/overlay_entry_lifecycle.dart';
import 'package:fushi/src/utils/components/fading_chrome_gate.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_destructive_confirm_dialog.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart'
    show isMediaOpenRefusal, nativeOpenFailureDiagnosis;
import 'package:fushi/src/utils/net/ffmpeg_relay_route.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_target.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_language_resolver.dart';
import 'package:fushi_engine/media/video/anime_source_video_path.dart';
import 'package:fushi/src/media/video/remote_subtitle_catalog.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_presence.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi/src/media/video/anime_source_launch_errors.dart';
import 'package:fushi/src/restricted/mihon_feature.dart';

part 'video_fushi/danmaku.part.dart';
part 'video_fushi/clip_export.part.dart';
part 'video_fushi/controls_visibility.part.dart';
part 'video_fushi/episode.part.dart';
part 'video_fushi/flicker_notice.part.dart';
part 'video_fushi/remote_disc_buffering.part.dart';
part 'video_fushi/subtitle.part.dart';
part 'video_fushi/subtitle_route.part.dart';
part 'video_fushi/subtitle_generate_launch.part.dart';
part 'video_fushi/controls_popover.part.dart';
part 'video_fushi/volume_osd.part.dart';
part 'video_fushi/apple_chrome.part.dart';
part 'video_fushi/chrome_skin.part.dart';
part 'video_fushi/chapter.part.dart';
part 'video_fushi/audio_track.part.dart';
part 'video_fushi/quality.part.dart';
part 'video_fushi/side_panel.part.dart';
part 'video_fushi/controls_theme.part.dart';
part 'video_fushi/speed.part.dart';
part 'video_fushi/lookup_favorite.part.dart';
part 'video_fushi/lookup_mining.part.dart';
part 'video_fushi/disc_menu.part.dart';
part 'video_fushi/mine_queue.part.dart';
part 'video_fushi/subtitle_caret.part.dart';
part 'video_fushi/fullscreen.part.dart';
part 'video_fushi/mini_window.part.dart';
part 'video_fushi/layout.part.dart';
part 'video_fushi/playback_remote.part.dart';
part 'video_fushi/remote_control.part.dart';
part 'video_fushi/advanced_mining.part.dart';
part 'video_fushi/sentence_audio_source.part.dart';
part 'video_fushi/web_source.part.dart';
part 'video_fushi/playback_driver.part.dart';
part 'video_fushi/jump_history.part.dart';
part 'video_fushi/theme_song.part.dart';
part 'video_fushi/subtitle_text_edit.part.dart';
part 'video_fushi/companion.part.dart';
part 'video_fushi/controller_lookup.part.dart';
part 'video_fushi/study_stats.part.dart';
part 'video_fushi/portrait.part.dart';
part 'video_fushi/live_channel.part.dart';
part 'video_fushi/live_chat.part.dart';
part 'video_fushi/untimed_audio.part.dart';
part 'video_fushi/subtitle_browser.part.dart';

/// 一次「当前主字幕是不是对齐产物」检查：起跑时的代次 + 结果（见
/// `_startPrimarySubtitleAlignmentCheck`）。
typedef _SubtitleAlignmentCheck = ({
  VideoEpisodeTask task,
  Future<bool> aligned,
});

/// 视频页：media_kit 播放器 + 可点击字幕 overlay（点词查词 + 制卡）。
///
/// 装配：[VideoPlayerController.load] 打开视频 + cue 同步 → [Stack] 叠
/// [Video]（media_kit 桌面控制：播放/进度/音量/全屏 + 顶栏字幕轨/音轨切换）
/// 与 [VideoSubtitleOverlay]（逐字符可点）。
///
/// 查词浮层与阅读器/词典页**统一**：点字幕字符 → [_lookupAt] 经
/// [DictionaryPageMixin] 的 [pushNestedPopup] 推入 [DictionaryPopupLayer] 浮层
/// （popup.html WebView，与书内/词典页同款：递归查词 + 单词发音 + auto-read +
/// 制卡），并用被点字符的屏幕 rect 定位。制卡走 mixin 的 [onMineEntry]——视频页
/// 覆写它注入视频专属上下文：当前帧截图 coverPath + 当前字幕 cue 的音频片段
/// （裁**当前选中音轨**）sasayakiAudioPath + 例句 sentence + 单词发音
/// （popup.js 已把 `{audio}` 写进 fields）。
///
/// 全屏：media_kit 全屏是独立 root 路由，复用同一 `controls` builder，故
/// [VideoSubtitleOverlay] 包进 controls builder（[_buildVideoControls]）随全屏
/// 一起进路由，保证全屏时字幕仍显示且可点查词。
///
/// 查词浮层用**根 Overlay**（`Overlay.of(context, rootOverlay: true)`）渲染，而非本页
/// `Stack`——这样全屏（media_kit 推到根 navigator 的独立路由）时浮层也能浮在全屏画面
/// **之上**，窗口/全屏统一一套。根 Overlay 在 [FushiAppUiScale] 的 `FittedBox` 之内
/// （挂在 `MaterialApp.builder`），其坐标空间是**缩放后的小画布（view/s）**；若浮层直接在
/// 此渲染，其词典 WebView 会按小画布尺寸栅格化、再被外层 `FittedBox` 拉大 → **字糊**
/// （与 BUG-039 阅读器同源；BUG-051）。故 [_buildPopupOverlay] 把整棵浮层子树用
/// [FushiAppUiScaleNeutralizer] 中和回**真实视口尺寸、净缩放=1**，WebView 按原生像素密度
/// 渲染 → 清晰。中和后浮层坐标系即真实屏幕空间（净变换=1），与 `localToGlobal` 的字符
/// rect 同系，故 [_lookupAt] **直接**用该屏幕 rect 定位（不再 ÷s 换算到画布），界面任意
/// 缩放下定位都不偏。
///
/// 制卡取 cue 的纯函数：按播放位置 [positionMs] 解析「用户正在学的那条字幕句」，
/// 供 [VideoFushiPage] 制卡裁真实句子音频段用（TODO-104b / BUG-188）。
///
/// **为什么不直接复用 [VideoPlayerController.currentCue]**：`currentCue` 被字幕显示
/// 语义独占——句间静音 gap / 末句之后必须清成 null（真实字幕在时间窗结束后就该消失，
/// BUG-074）。用户常在「字幕刚消失的那一瞬」（已暂停、字幕条已撤但查词浮层还在）制卡，
/// 此刻 `currentCue == null`，制卡链路（`_lastLookupCue ?? currentCue`）拿不到 cue →
/// 句子音频字段空。这是**数据所有权冲突**：同一个 `_currentCue` 既服务 UI 显示又被制卡
/// 复用。本函数让制卡走**独立的按位置解析**，不复用被 gap 清空的 UI 状态。
///
/// 解析规则（与字幕显示同一 [effectiveSubtitlePositionMs] 坐标系，保证裁的就是用户看到
/// 的那句）：
/// 1. [JsonAlignmentParser.findCueIndex] 精确命中（位置落在某条 cue 的 `[startMs, endMs]`
///    闭区间内）→ 返回该 cue（与字幕显示期一致，不改正常路径）。
/// 2. 命中 -1（gap / 早于首句）→ floor 回退：取「起点 `startMs <= effectivePos` 的最后一条
///    cue」=用户最后看到、正在学的那句。
/// 3. floor 也无（位置早于全部 cue，一句都没起播过）/ 空 cue → 返回 null，制卡诚实留空。
AudioCue? resolveMiningCueForPosition({
  required List<AudioCue> cues,
  required int positionMs,
  required int delayMs,
}) {
  final int idx = resolveMiningCueIndexForPosition(
    cues: cues,
    positionMs: positionMs,
    delayMs: delayMs,
  );
  return idx >= 0 ? cues[idx] : null;
}

/// 解析查词浮层（及其制卡）应锚定的字幕 cue（BUG-966）。
///
/// 两条查词入口共用 [_VideoLookupFavorite._lookupAt]，但被查词句的 cue 来源不同：
/// - **主画面字幕 overlay 点字符查词**：点的就是当前正在显示的字幕，[overrideCue] 传 null，
///   回落到 [currentCue]（句间 gap / 末句后为 null）→ 再按播放位置解析（TODO-104b / BUG-188）。
/// - **字幕跳转列表点词查词**：用户点的是列表里**任意一条**字幕，可能远离播放头（点列表只
///   暂停、不 seek），此时必须用被点的 [overrideCue]；否则制卡区间会锚到播放位置那句，
///   卡片句子文本是被点条目、句子音频却截自播放位置那句，声音对不上（BUG-966）。
///
/// 优先级：[overrideCue]（列表明确指定的句） > [currentCue]（overlay 正显示的句） >
/// 按播放位置解析（gap / 末句后兜底）。三者皆无 → null，制卡诚实留空。
AudioCue? resolveVideoLookupAnchorCue({
  AudioCue? overrideCue,
  AudioCue? currentCue,
  required List<AudioCue> cues,
  required int positionMs,
  required int delayMs,
}) {
  return overrideCue ??
      currentCue ??
      resolveMiningCueForPosition(
        cues: cues,
        positionMs: positionMs,
        delayMs: delayMs,
      );
}

/// 同 [resolveMiningCueForPosition]，但返回**下标**而非 cue 对象（一句都没起播过 / 空 cue
/// 返回 -1）。跨字幕制卡（TODO-102）按下「开始/结束」时要记录 cue 的**下标**来界定区间，
/// 而单句制卡只要 cue 对象——两者共用同一套「精确命中 → floor 兜底」解析，避免漂移。
int resolveMiningCueIndexForPosition({
  required List<AudioCue> cues,
  required int positionMs,
  required int delayMs,
}) {
  if (cues.isEmpty) return -1;
  final int effectivePos = effectiveSubtitlePositionMs(positionMs, delayMs);
  // 1. 精确命中：位置落在某条 cue 的时间窗内（与字幕显示期同一判据）。
  final int hit = JsonAlignmentParser.findCueIndex(
    cues: cues,
    positionMs: effectivePos,
  );
  if (hit >= 0) return hit;
  // 2. gap / 末句后：floor 找「起点 <= 当前位置」的最后一条 cue（用户最后看到的那句）。
  //    [cues] 由 [VideoPlayerController.setCues] 保证按 startMs 升序，可二分。
  int lo = 0;
  int hi = cues.length;
  while (lo < hi) {
    final int mid = (lo + hi) >>> 1;
    if (cues[mid].startMs <= effectivePos) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  // 3. 位置早于全部 cue（lo - 1 < 0）：一句都没起播过，诚实返回 -1。
  return lo - 1;
}

/// TODO-680 / BUG-392：把 cue 时间轴上的制卡区间反算回**播放器时间轴**。
///
/// cue 命中走 [effectiveSubtitlePositionMs]：`effective = playerPos - delayMs`，即
/// 文本字幕 cue 的 `startMs`/`endMs` 都是**字幕文件原始坐标**，制卡选句时用减法把
/// 播放位置换算到字幕坐标后再匹配（[resolveMiningCueIndexForPosition]）。但裁句子音频 /
/// 导出封面 GIF 是按**播放器时间轴**对视频文件抽取的——必须做与 [effectiveSubtitlePositionMs]
/// 相反方向的逆变换 `playerPos = subtitleTime + delayMs`，否则 `delayMs != 0` 时裁出来的
/// 音频/封面整体偏移 `delayMs`（裁的是字幕原始窗而非用户实际听到/看到的播放窗）。
///
/// 与 [VideoPlayerController.cueSeekTargetMs]（句子 seek 的逆变换）同一方向、同一真相源，
/// 只是这里作用于制卡裁剪区间。下界 clamp 到 0（播放时间不为负）。手机遥控的网页播放器页
/// 也按它换算。
int miningClipTimeMs(int subtitleTimeMs, int delayMs) =>
    (subtitleTimeMs + delayMs).clamp(0, 1 << 30);

/// Shared subtitle transcript suffix lookup, retained for existing callers.
String subtitleLookupTerm(String sentence, int graphemeIndex) =>
    subtitleTranscriptLookupTerm(sentence, graphemeIndex);

({int start, String term}) subtitleLookupSpan(
  String sentence,
  int graphemeIndex,
) => subtitleTranscriptLookupSpan(sentence, graphemeIndex);

/// 画面字幕悬停查词的「同一个词」判据（查词卡顿：划过一个多字词只查一次）。
///
/// 两条任一成立即视为同一个词、不再发起查词：
/// 1. 命中字位落在当前查词高亮 [activeHighlight] 里——高亮是引擎回报的命中词（与阅读器
///    悬停「落在 matchedRanges 内即同词」同语义），只在弹窗栈可见时非空；
/// 2. 与上次悬停同句，且查词起点 [spanStart]（[subtitleLookupSpan]：拉丁词回退到词首，
///    其余脚本即命中字位）与上次 [lastSpanStart] 相同——查询串完全相同，重查只会得到同一
///    结果；覆盖引擎结果回来之前（高亮尚未写入）在同一个拉丁词里移动的情形。
@visibleForTesting
bool isSameSubtitleHoverWord({
  required String sentence,
  required int graphemeIndex,
  required int spanStart,
  required int? cueStartMs,
  required String lastSentence,
  required int lastSpanStart,
  required SubtitleLookupHighlight? activeHighlight,
}) {
  if (activeHighlight != null &&
      cueStartMs != null &&
      activeHighlight.covers(
        sentence: sentence,
        cueStartMs: cueStartMs,
        graphemeIndex: graphemeIndex,
      )) {
    return true;
  }
  return sentence == lastSentence && spanStart == lastSpanStart;
}

/// 引擎回报的匹配长度是**码点**数（`bestLength` / [lookupHighlightCharCount]），
/// 字幕逐字登记按 **grapheme**；把查询串 [term] 的前 [matchedRunes] 个码点折算成
/// grapheme 数，供 [SubtitleLookupHighlight.graphemeCount]。拉丁/假名两者相等，
/// 带组合字符 / emoji 时不会把一个 grapheme 切成半个。非正数返回 0。
int lookupHighlightGraphemeCount(String term, int matchedRunes) {
  if (matchedRunes <= 0 || term.isEmpty) return 0;
  return String.fromCharCodes(term.runes.take(matchedRunes)).characters.length;
}

/// 手柄查词模式的选区右端上限（`ControllerLookupTarget.lookupAtCursor` 的
/// `maxGraphemes`）落到字幕查询串上：把 [term]（[subtitleLookupSpan] 的查询串，从
/// 查词起点到句尾）截到前 [maxGraphemes] 个字素。null = 不截（交给词典最长匹配）；
/// 上限至少 1 个字素；不超过串长时原样返回。按字素截，组合字符 / emoji 不会被劈开。
String capSubtitleLookupTerm(String term, int? maxGraphemes) {
  if (maxGraphemes == null) return term;
  final Characters graphemes = term.characters;
  final int cap = maxGraphemes < 1 ? 1 : maxGraphemes;
  if (cap >= graphemes.length) return term;
  return graphemes.take(cap).toString();
}

@visibleForTesting
String videoFavoriteCacheKey({
  required String text,
  required int? startMs,
  required int? episodeIndex,
  required bool isPlaylist,
}) {
  final int? normalizedEpisodeIndex = isPlaylist ? episodeIndex : null;
  return startMs == null
      ? 'legacy|$text'
      : 'cue|${normalizedEpisodeIndex ?? 'single'}|$startMs|$text';
}

/// 一句字幕认哪些收藏键（[videoFavoriteCacheKey]）：有 cue 时认 `startMs (+集下标)`
/// 键，再兼容没有 startMs 的旧 text-only 条目；没有 cue 的查词句只认旧 text-only 条目。
/// [sentence] 先 trim（镜像键也是 trim 过的文本），trim 后为空不认任何键。
///
/// 镜像查询（[videoSentenceFavoritedInMirror]）与取消收藏时的库内匹配
/// （[videoFavoriteMatchesSentence]）都从这里取键：判据只写这一次，星标亮着的句子
/// 取消收藏一定删得到（旧 text-only 条目带了集下标时两边曾经不一致，#3722 c51 遗留）。
@visibleForTesting
List<String> videoFavoriteLookupKeys({
  required String sentence,
  required int? cueStartMs,
  required int? episodeIndex,
  required bool isPlaylist,
}) {
  final String text = sentence.trim();
  if (text.isEmpty) return const <String>[];
  return <String>[
    if (cueStartMs != null)
      videoFavoriteCacheKey(
        text: text,
        startMs: cueStartMs,
        episodeIndex: episodeIndex,
        isPlaylist: isPlaylist,
      ),
    videoFavoriteCacheKey(
      text: text,
      startMs: null,
      episodeIndex: null,
      isPlaylist: isPlaylist,
    ),
  ];
}

/// 一句字幕在收藏镜像（[videoFavoriteCacheKey] 键集）里是否已收藏（video-25）。
///
/// 查词浮层星标与字幕条 / 跳转列表星标都读它：同一份镜像、同一个判据，两处不会各说
/// 各话。认哪些键见 [videoFavoriteLookupKeys]。
bool videoSentenceFavoritedInMirror(
  Set<String> mirror, {
  required String sentence,
  required int? cueStartMs,
  required int? episodeIndex,
  required bool isPlaylist,
}) => videoFavoriteLookupKeys(
  sentence: sentence,
  cueStartMs: cueStartMs,
  episodeIndex: episodeIndex,
  isPlaylist: isPlaylist,
).any(mirror.contains);

/// 收藏库里的一条 [favorite] 是不是这句字幕的收藏（取消收藏 / 加收藏前去重用）：它的
/// 镜像键（与镜像填充同一个算法）落在 [videoFavoriteLookupKeys] 里。只比内容与位置，
/// 来源 / 所属书由调用方先过滤。
@visibleForTesting
bool videoFavoriteMatchesSentence(
  FavoriteSentence favorite, {
  required String sentence,
  required int? cueStartMs,
  required int? episodeIndex,
  required bool isPlaylist,
}) =>
    videoFavoriteLookupKeys(
      sentence: sentence,
      cueStartMs: cueStartMs,
      episodeIndex: episodeIndex,
      isPlaylist: isPlaylist,
    ).contains(
      videoFavoriteCacheKey(
        text: favorite.text.trim(),
        startMs: favorite.normCharOffset,
        episodeIndex: favorite.sectionIndex,
        isPlaylist: isPlaylist,
      ),
    );

/// TODO-897 / BUG-805：缺失资源对话框的用户选择。「重新导入」现为真动作
/// （单视频重链选文件 / 播放列表打开导入对话框），不再有独立「重新选择文件」项。
enum _MissingResourceChoice { reimport, delete, cancel }

/// TODO-1213：视频（尤其网络流）加载阶段。裸转圈无反馈会让用户以为卡死，
/// [_VideoFushiPageState._buildLoadingBody] 据此显示对应阶段文案：连接流 → 下载
/// 字幕 → 缓冲 → 准备。纯 UI 状态，不影响 controller.load 时序。
enum _VideoLoadPhase { connecting, downloadingSubtitle, buffering, preparing }

/// 统一合集 Phase 3：播放列表上下文里的一集（剧集面板 / 上下集 / 自动连播 / 预热用）。
///
/// 本地播放列表：[bookUid] = 成员集自己的 VideoBooks 行 uid（换集靠 pushReplacement 到
/// 该集的单视频页）、[path] = 该集视频路径（预热用）。远端播放列表：[bookUid] = null、
/// [path] = ''（换集靠 episodeIndex 向 host 建流，不走 pushReplacement）。
class _PlaylistEpisodeRef {
  const _PlaylistEpisodeRef({
    this.bookUid,
    required this.title,
    this.displayTitle,
    this.path = '',
    this.coverPath,
    this.coverUrl,
    this.coverCacheKey,
    this.localCoverUid,
    this.completed = false,
    this.started = false,
    this.progress,
    this.sectionKey,
    this.positionMs = 0,
    this.episodeNumber,
    this.siteUrl,
    this.collectionId,
    this.unavailable = false,
  });
  final String? bookUid;
  final String title;

  /// 换到这一集时新页的合集上下文；null = 沿用本页的。只有频道列表跨合集
  /// （[_VideoLiveChannel._loadChannelLineup]）才给。
  final int? collectionId;

  /// 上次打不开的直播频道。
  final bool unavailable;

  /// 站点自己的剧集（Netflix metadata）里这一集的 watch 地址：网页档原地换集时同一个
  /// WebView 导航过去（[_WebVideoPlaybackController._siteUrlOf]；每集一本书的列表直接用
  /// [path]）。其余列表为 null。
  final String? siteUrl;

  /// 生效分栏键：本地集是文件名派生叠上手动分栏 / 手动季集指定（见
  /// `loadCollectionSections`）；互联远端合集成员是 host 下发的生效分栏
  /// （`RemoteVideoInfo.collectionGroupKey`，BUG-5084）。null = 旧单行多集播放列表 /
  /// 在线源集，面板按 [path] / [title] 现场派生。
  final String? sectionKey;

  /// 剧集面板展示名（v68 Jellyfin 对齐：集级刮削集名）。null = 无集级集名，
  /// 面板回落 [title]。**刻意与 [title] 分开**：title 还流向制卡
  /// documentTitle（「系列名 - 剧集名」），换成刮削集名会静默改卡片字段。
  final String? displayTitle;

  final String path;

  /// 本机封面文件路径（本地集：`video_books.coverPath`）。
  final String? coverPath;

  /// 互联/远端封面 URL（远端合集成员：`RemoteVideoInfo.coverUrl`）。
  final String? coverUrl;

  /// 远端封面的稳定磁盘缓存键（用 `RemoteVideoInfo.id`）。
  final String? coverCacheKey;

  /// 远端连播的本地取图身份，不参与换集或进度键计算。
  final String? localCoverUid;
  String? get coverUid => localCoverUid ?? bookUid;

  /// 看完 / 在看（本地集：`completedAt` / `lastPositionMs`；远端集无口径恒
  /// false）。剧集面板右上角标（Jellyfin played 勾）的数据源——轨道组件本就
  /// 支持，此前面板一直没喂。
  final bool completed;
  final bool started;

  /// 观看进度 0..1（断点 / 时长），只在两者都已知时给（远端 host 下发时长；
  /// 本地集行没有时长列，恒 null）。选集卡底部进度条的数据源，纯展示。
  final double? progress;

  /// 本地集的续播点（`video_books.lastPositionMs`；远端集恒 0）。一文件多集时据此
  /// 挑「续播点所在那一集」的剧照（`videoFileEpisodeStillImage`，与合集选集页同口径）。
  final int positionMs;

  /// 卡片角标集号的显式值：播放列表是列表顺位（标题里的数字不是集号）。null = 按
  /// [path] / [title] 解析（BUG-1544）。
  final int? episodeNumber;
}

class VideoFushiPage extends ConsumerStatefulWidget {
  const VideoFushiPage({
    required this.bookUid,
    required this.repo,
    this.unattended = false,
    this.playlistCollectionId,
    this.youtubePlaylistId,
    this.initialEpisodeIntent = EpisodeStartIntent.initialOpen,
    this.initialCueStartMs,
    this.initialRemoteFavorite,
    this.sourceReview,
    this.sourceReviewSession,
    this.initialEpisodeIndex,
    this.initialSubtitleListVisible = false,
    this.initialFullscreen = false,
    this.initialImmersiveLocked = false,
    this.openBlurayMenu = false,
    this.discLaunchCover,
    this.discLaunchOrigin,
    this.webSite,
    this.webBackToBrowser = false,
    this.webReturnState,
    this.webHosting,
    this.remoteDisc,
    this.subtitleGenerateLaunch,
    super.key,
  }) : remoteInfo = null,
       remoteClient = null,
       ownsRemoteClient = false,
       remoteCollectionMembers = null,
       remoteCollectionMemberClients = null;

  VideoFushiPage.remote({
    required RemoteVideoInfo info,
    required this.repo,
    required RemoteVideoClient client,
    this.initialCueStartMs,
    this.initialRemoteFavorite,
    this.sourceReview,
    this.sourceReviewSession,
    this.initialEpisodeIndex,
    this.initialSubtitleListVisible = false,
    this.remoteCollectionMembers,
    this.remoteCollectionMemberClients,
    this.ownsRemoteClient = false,
    this.initialFullscreen = false,
    super.key,
  }) : bookUid = info.id,
       remoteInfo = info,
       remoteClient = client,
       initialImmersiveLocked = false,
       openBlurayMenu = false,
       discLaunchCover = null,
       discLaunchOrigin = null,
       webSite = null,
       webBackToBrowser = false,
       webReturnState = null,
       webHosting = null,
       remoteDisc = null,
       subtitleGenerateLaunch = null,
       unattended = false,
       playlistCollectionId = null,
       youtubePlaylistId = null,
       initialEpisodeIntent = EpisodeStartIntent.initialOpen;

  final String bookUid;
  final VideoBookRepository repo;
  final RemoteVideoInfo? remoteInfo;
  final RemoteVideoClient? remoteClient;

  /// [remoteClient] 是不是调用方为这一页现建、交给本页的（媒体服务器收藏跳转按条目 id
  /// 现解析出的客户端，`resolveMediaServerItemLaunch`，BUG-5402）。真 = 退页时与本页
  /// 自建的流客户端同一条收尾（[RemoteClientTeardown]，等断点落库 / 停止上报用完再关）；
  /// 假（缺省）= 归调用方（互联 host、浏览页的媒体服务器浏览器），本页不碰。
  final bool ownsRemoteClient;

  /// 客户端互联视频合集播放：本远端视频所属合集的**有序成员**（含自己）。非空且 >1 = 作为
  /// 合集某一集打开，播放器据此建剧集列表 + 跨成员自动连播（成员各自独立 video id，换集换
  /// 的是成员 id 而非同 id 的 episodeIndex）。null/单元素 = 独立单视频打开。远端专用；本地走
  /// [playlistCollectionId]，host-playlist 走 host 下发的 [RemoteVideoInfo.episodes]。
  final List<RemoteVideoInfo>? remoteCollectionMembers;

  /// [remoteCollectionMembers] 里**不归 [remoteClient]** 的成员各自的来源（成员 id →
  /// client）：跨来源合集（互联 / 媒体服务器 / 云盘并存，拍板台 pr4581-remote-sources）
  /// 连播时每集按自己的来源取流。null / 表里没有的成员 = [remoteClient]。归调用方。
  final Map<String, RemoteVideoClient>? remoteCollectionMemberClients;

  /// 统一合集 Phase 3：本集所属 playlist 合集 id（非空 = 作为播放列表某一集打开，
  /// player 据此建兄弟集列表 + 剧集面板 + 上下集 + 自动连播；null = 独立单视频打开）。
  /// 本地专用；远端播放列表走 host 驱动的 episodeIndex，不用此字段。
  final int? playlistCollectionId;

  /// 本集是从这份 YouTube 播放列表里打开的（浏览器 `watch?v=…&list=…` 交接过来，拍板台
  /// zGXhhMAglH）：选集面板列出整份播放列表，每一集是一本独立的流媒体书，换集 = 换到那
  /// 一本的播放页（与 [playlistCollectionId] 同一套换页语义，见 `stream_book_episodes.dart`）。
  final String? youtubePlaylistId;

  /// 换页也要保留「上一集 / 自动连播从头」的语义。收藏和制卡回看带的精确位置优先。
  final EpisodeStartIntent initialEpisodeIntent;
  final int? initialCueStartMs;

  /// Remote favorite keeps its subtitle identity until both tracks are loaded.
  final FavoriteSentence? initialRemoteFavorite;
  final CardSourceLink? sourceReview;
  final SourceReviewSession? sourceReviewSession;
  final int? initialEpisodeIndex;
  final bool initialSubtitleListVisible;

  /// BUG-839：作为「从全屏页连播/换集而来」的新页打开——首帧就绪后自动重进全屏路由，
  /// 保持连播全屏沉浸不被换集打断。仅本地 pushReplacement 换集在换集前处于全屏时置真
  /// （见 [_VideoEpisode._switchEpisode]），以及全屏中被遥控跳到另一部视频的收藏
  /// （`_openRemoteVideoFavorite`；媒体服务器条目经远端构造器接管，BUG-5402）；
  /// 其余首开 / 远端恒 false。
  final bool initialFullscreen;

  /// 作为「从沉浸锁定态换集 / 连播而来」的新页打开：首帧起就处于沉浸锁定
  /// （cehHSgF04K）。本地换集是 pushReplacement 新页，锁定态是页面局部状态
  /// （[_VideoFushiPageState._immersiveLocked]），不交接就随旧页一起丢——自动连播
  /// 每进一集都把用户踢出沉浸。仅本地换集（[_VideoEpisode._switchEpisode]）置真；
  /// 远端 / 网页换集原地换流、页面不换，锁定态天然保留。
  final bool initialImmersiveLocked;

  /// Open the disc-authored menu, without loading the representative title.
  final bool openBlurayMenu;

  /// 原盘会话启动动画的封面与起点（卡片的全局矩形；null = 居中卡片大小）。只在
  /// [openBlurayMenu] 且「原盘启动动画」设置开着时使用。
  final ImageProvider? discLaunchCover;
  final Rect? discLaunchOrigin;

  /// 「在线源 › 网站」的站点入口：不读库，按 [webVideoSiteRow] 的伪书在网页档打开站点；
  /// 播起某一集时这一集才落库、本页身份换成它（web_source.part.dart `_bindWebEpisode`）。
  final WebVideoSite? webSite;

  /// 本页是 app 内浏览器「用 Fushi 播放」交接过来的播放器层：返回 / 离开观看页都关掉本页、
  /// 回到交接它的那个浏览器标签页（离开去的地址经 [WebVideoBrowserReturn] 交回标签页加载）。
  /// 为 false（从视频库打开的网页书）时离开观看页换成一个浏览器页打开那个地址。用户只看到
  /// 一个浏览器：`docs/specs/2026-11-01-one-browser.md`。
  final bool webBackToBrowser;

  /// 网页档：制卡队列在内置档重放完换回本页时带回的重放前状态（站点字幕轨 / 音轨 / 位置），
  /// 画面就绪后原样恢复（web_source.part.dart `_applyWebPendingRestore`）。
  final WebMineReturnState? webReturnState;

  /// 网页档的播放档位（「制卡优先」= [WebVideoHosting.builtin] / 「画质优先」=
  /// [WebVideoHosting.windowed]）；null = 按站点偏好与默认规则定（[resolveWebVideoHostingFromPrefs]）。
  /// 本页换档（[_VideoWebSource._switchWebHosting]）与制卡重放换回来时给。
  final WebVideoHosting? webHosting;

  /// 流式原盘会话（远端原盘第二期）：盘在已配对 host 上，libmpv 经 HTTP 读它。只与
  /// [openBlurayMenu] 一起用（入口 [neutralizedRemoteDisc]）；本机没有这张盘的库行，
  /// 会话里的标题不绑定库行、不写进度。
  final RemoteDiscMenuSource? remoteDisc;

  /// 一次性启动任务「打开就生成字幕」（浏览器扩展的深链，`subtitle_generate_link_launch.dart`）：
  /// 这一集能跑字幕生成管线时打开字幕工作台并开始拉整集音频；它的字幕语言是这一程默认字幕
  /// 的首选语言。null = 普通打开。只给这一页，换集换出去的新页不带。
  final VideoSubtitleGenerateLaunch? subtitleGenerateLaunch;

  /// 由程序（`fushi_cli library open` / AI 助手）打开，不是用户点开的：播起来之前不算观看，
  /// 不写断点、最近播放与观看时长（[VideoUnattendedOpenGate]）。
  final bool unattended;

  /// 打开视频播放页的**唯一入口**：在路由层用 [FushiAppUiScaleNeutralizer] 把整页中和
  /// （与阅读器 [ReaderFushiSource.buildLaunchPage] 同范式）。
  ///
  /// 根因（用户报「视频没画面」）：全局 [FushiAppUiScale] 用 `FittedBox(BoxFit.fill)` 把
  /// 整棵子树渲染进一个缩放画布再拉大；media_kit 的 [Video] 在桌面是平台 Texture，落在
  /// 缩放画布里会被栅格化再放大 → 糊甚至空白（无画面）。阅读器早已在路由层中和，视频页
  /// 此前三个 push 点都漏了这层 → 用户调过界面缩放后视频就没画面。统一收口到这里，让
  /// [Video] 的 Texture 落在净缩放=1 的真实视口、按原生密度渲染，并杜绝再漏第四处。
  static Widget neutralized({
    required String bookUid,
    required VideoBookRepository repo,
    int? playlistCollectionId,
    String? youtubePlaylistId,
    EpisodeStartIntent initialEpisodeIntent = EpisodeStartIntent.initialOpen,
    int? initialCueStartMs,
    FavoriteSentence? initialRemoteFavorite,
    CardSourceLink? sourceReview,
    SourceReviewSession? sourceReviewSession,
    int? initialEpisodeIndex,
    bool initialSubtitleListVisible = false,
    bool initialFullscreen = false,
    bool initialImmersiveLocked = false,
    bool openBlurayMenu = false,
    ImageProvider? discLaunchCover,
    Rect? discLaunchOrigin,
    WebVideoSite? webSite,
    bool webBackToBrowser = false,
    WebMineReturnState? webReturnState,
    WebVideoHosting? webHosting,
    VideoSubtitleGenerateLaunch? subtitleGenerateLaunch,
    bool unattended = false,
  }) => FushiAppUiScaleNeutralizer(
    child: VideoFushiPage(
      bookUid: bookUid,
      repo: repo,
      playlistCollectionId: playlistCollectionId,
      youtubePlaylistId: youtubePlaylistId,
      initialEpisodeIntent: initialEpisodeIntent,
      initialCueStartMs: initialCueStartMs,
      initialRemoteFavorite: initialRemoteFavorite,
      sourceReview: sourceReview,
      sourceReviewSession: sourceReviewSession,
      initialEpisodeIndex: initialEpisodeIndex,
      initialSubtitleListVisible: initialSubtitleListVisible,
      initialFullscreen: initialFullscreen,
      initialImmersiveLocked: initialImmersiveLocked,
      openBlurayMenu: openBlurayMenu,
      discLaunchCover: discLaunchCover,
      discLaunchOrigin: discLaunchOrigin,
      webSite: webSite,
      webBackToBrowser: webBackToBrowser,
      webReturnState: webReturnState,
      webHosting: webHosting,
      subtitleGenerateLaunch: subtitleGenerateLaunch,
      unattended: unattended,
    ),
  );

  /// 远端原盘的流式原盘会话（[remoteDisc]）。[bookUid] 是只作身份的合成 id，不对应
  /// 本机任何库行。
  static Widget neutralizedRemoteDisc({
    required RemoteDiscMenuSource remoteDisc,
    required VideoBookRepository repo,
    ImageProvider? discLaunchCover,
    Rect? discLaunchOrigin,
  }) => FushiAppUiScaleNeutralizer(
    child: VideoFushiPage(
      bookUid: 'remote-disc:${remoteDisc.manifest.discKey}',
      repo: repo,
      openBlurayMenu: true,
      discLaunchCover: discLaunchCover,
      discLaunchOrigin: discLaunchOrigin,
      remoteDisc: remoteDisc,
    ),
  );

  static Widget neutralizedRemote({
    required RemoteVideoInfo info,
    required VideoBookRepository repo,
    required RemoteVideoClient client,
    int? initialCueStartMs,
    FavoriteSentence? initialRemoteFavorite,
    CardSourceLink? sourceReview,
    SourceReviewSession? sourceReviewSession,
    int? initialEpisodeIndex,
    bool initialSubtitleListVisible = false,
    List<RemoteVideoInfo>? remoteCollectionMembers,
    Map<String, RemoteVideoClient>? remoteCollectionMemberClients,
    bool ownsRemoteClient = false,
    bool initialFullscreen = false,
  }) => FushiAppUiScaleNeutralizer(
    child: VideoFushiPage.remote(
      info: info,
      repo: repo,
      client: client,
      initialCueStartMs: initialCueStartMs,
      initialRemoteFavorite: initialRemoteFavorite,
      sourceReview: sourceReview,
      sourceReviewSession: sourceReviewSession,
      initialEpisodeIndex: initialEpisodeIndex,
      initialSubtitleListVisible: initialSubtitleListVisible,
      remoteCollectionMembers: remoteCollectionMembers,
      remoteCollectionMemberClients: remoteCollectionMemberClients,
      ownsRemoteClient: ownsRemoteClient,
      initialFullscreen: initialFullscreen,
    ),
  );

  /// BUG-2544：真进后台（`paused`）时是否由本页把播放暂停下来。
  ///
  /// [isPlaying] 是**暂停前那一刻**的播放态——它同时也是「回来要不要续播」的全部依据：
  /// 用户自己按了暂停再切走的，回来必须仍是暂停（返回 false → 不置标记 → 不恢复）。
  /// [hasNativePlayer] 挡掉网页播放器路径（见 [VideoPlayerController.hasNativePlayer]：
  /// 那条 pause/play 都是 no-op，接管只会留下一个兑现不了的标记）。
  ///
  /// 只在 `paused` 用，不在 `hidden` 用：`hidden` 在移动端只是 `paused` 前的过渡态，
  /// 而在桌面它就是「窗口最小化」的终态——桌面最小化历来不暂停视频（media_kit 那套
  /// 也只认 `paused`/`detached`，桌面根本到不了），接管不该顺手改掉这个行为。
  /// 纯函数，供单测直接验证。
  @visibleForTesting
  static bool shouldPauseForBackground({
    required bool isPlaying,
    required bool hasNativePlayer,
  }) => isPlaying && hasNativePlayer;

  /// 拍板台 42UUu_kcwD：[shouldPauseForBackground] 成立（正在播、真播放器）之后，
  /// 是「后台继续放声音」（只挂起视频轨）还是照 BUG-2544 暂停。
  ///
  /// [backgroundPlayEnabled]：视频设置「后台继续播放声音」（默认关）。
  /// [isMobile]：只有手机 / 平板会走到真后台的 `paused`；桌面最小化本来就不暂停，
  /// 这里显式要求移动端，免得哪天桌面也收到 `paused` 时被这个开关改了行为。
  /// 纯函数，供单测直接验证。
  @visibleForTesting
  static bool shouldKeepAudioInBackground({
    required bool backgroundPlayEnabled,
    required bool isMobile,
  }) => backgroundPlayEnabled && isMobile;

  /// 点查词浮层外的 dismiss barrier 命中了字幕字符时，是否应「换词」（对该字符重新查词、
  /// 替换可见浮层）而非「逐层关顶层」（TODO-758 / BUG-410，纯函数供单测）。
  ///
  /// 仅在**非嵌套**（[topVisibleIndex] <= 0：只有顶层可见，或仅剩隐藏热槽返回 -1）且确实
  /// 命中字幕字符（[hitSubtitle]）时才换词——单层查词点同句另一个字符切换查词是合理交互。
  /// 嵌套态（[topVisibleIndex] > 0，存在父层）下底部字幕仍清晰渲染、其字符矩形持续绑定，
  /// 用户点第 2+ 个窗外面常落在字幕文字上 → 若仍换词会把整栈替换掉，顶层窗没关而是被替换
  /// （位置相关、间歇）。故嵌套态点外一律返回 false（逐层关一层，与 reader dismissTopPopup
  /// 同语义）。
  @visibleForTesting
  static bool shouldSwitchWordOnBarrierTap({
    required int topVisibleIndex,
    required bool hitSubtitle,
  }) => topVisibleIndex <= 0 && hitSubtitle;

  /// Shift-悬停在查词浮层 barrier 上「连续切换查词」的移动节流阈值（像素，BUG-861）。
  /// 与字幕盒 [VideoSubtitleOverlay] 的 `_kShiftHoverThresholdPx` / 阅读器 barrier hover
  /// 的 8px 同构：鼠标移动未超此阈值不重复查词，越过阈值 + 命中新字符才换词。
  static const double barrierHoverThresholdPx = 8;

  /// 悬停查词「指针离开 ⇒ 自动关浮层并续播」的意图确认窗口（用户诉求：悬停查完词把
  /// 鼠标移开就该继续播，不用再点一下空白）。
  ///
  /// 为什么要有这个窗口、而不是 hover 一 miss 就立刻关：浮层锚在被查字符**旁边**，指针
  /// 从字幕移到浮层上的路径几乎必然横穿一段 barrier 空白（两者之间本就有间距），那一路
  /// 的 hover 事件全是「既没命中字幕、也还没进浮层」。零延迟关栈会让「想去浮层里翻词条」
  /// 这个最常见的后续动作当场被打断——浮层在指针抵达前就关掉了。故 miss 只起表不动手，
  /// 指针落到浮层上（[_VideoFushiPageState._pointerOverLookupPopup]）或重新命中字幕即
  /// 撤表。这是 hover-intent 的意图判读，不是拿延迟去盖状态同步问题：到期后仍要把全部
  /// 条件（[shouldAutoResumeOnHoverLeave]）重新核一遍才动手。
  static const Duration hoverLeaveResumeGrace = Duration(milliseconds: 320);

  /// 悬停离开判定自己的移动节流阈值（像素）。与换词那条（[barrierHoverThresholdPx]）分开
  /// 记账：换词在「未按 Shift 且未开悬停即查词」时会把锚点复位成零以便下次立刻触发（见
  /// [_VideoFushiPageState._onDismissBarrierHover]），离开判定不吃那条复位，否则松开 Shift
  /// 后的每一个 hover 事件都要跑两次几何命中反查。
  static const double hoverLeaveThresholdPx = 4;

  /// 悬停触发的查词会话中，指针离开后是否应自动关掉浮层栈并恢复播放。
  ///
  /// 逐条门控，缺一不可：
  /// - [enabled]：用户偏好 `resume_on_lookup_leave`（默认开；悬停本就是鼠标行为，设置项
  ///   走桌面门控）。
  /// - [openedByHover]：本次查词会话确由**悬停**发起。点击查词是「我要停在这儿看」的显式
  ///   意图，鼠标随手移开不该把它关掉，故点击发起的会话永不自动关，BUG-072 既有行为逐
  ///   像素不变。
  /// - [hasVisiblePopup]：还有可见浮层才谈得上关（只剩隐藏热槽 = 会话已结束）。
  /// - [pointerOverPopup]：指针在浮层上 = 用户正在读词条 / 递归查词，绝不关。
  /// - [overSubtitle]：指针仍在字幕字符（或字幕列表行）上 = 还在查词区里挪，那是换词不是
  ///   离开。
  /// - [caretHoldsPause]：字级选词光标会话激活时暂停由它持有
  ///   （[PlaybackHoldReason.caret]），鼠标放哪儿都不该替它决定续播。
  /// - [pointerOverFloatingBall]：指针停在应用内悬浮球上（[appFloatingBallPointerInside]）
  ///   = 要操作应用（反馈 / 截图……），不是离开去看视频（反馈 5yWS2o6U6q）。
  /// - [hiddenByDialog]：制卡 / 选句上下文 / 打开卡片这类对话框期间，浮层被**停靠到
  ///   屏外**（BUG-797/1040/1327 同族：`_popupHidingDialogDepth`），它那层 MouseRegion
  ///   随之离开指针并报 exit，而 `hasVisiblePopup` 看的是 controller 级 visible、仍为
  ///   true。不挡这条，用户点「制卡」后 320ms 就会被整栈关掉：制卡草稿被清、视频在
  ///   对话框背后播起来。
  ///
  /// 纯函数：与 [_VideoFushiPageState._fireHoverLeaveResume] 共用，供单测直接验证。
  @visibleForTesting
  static bool shouldAutoResumeOnHoverLeave({
    required bool enabled,
    required bool openedByHover,
    required bool hasVisiblePopup,
    required bool pointerOverPopup,
    required bool overSubtitle,
    bool caretHoldsPause = false,
    bool hiddenByDialog = false,
    bool pointerOverFloatingBall = false,
  }) =>
      enabled &&
      openedByHover &&
      hasVisiblePopup &&
      !pointerOverPopup &&
      !overSubtitle &&
      !caretHoldsPause &&
      !hiddenByDialog &&
      !pointerOverFloatingBall;

  /// 长按横向拖动连续调速的映射系数（TODO-338）：每 px 横向位移改变多少倍速。
  /// 200px ≈ 1.0x，故拖半屏（~600px）≈ ±3x，覆盖 [longPressDragMinSpeed]..
  /// [longPressDragMaxSpeed] 全程而手感不过敏。
  static const double longPressDragSpeedPerPixel = 1.0 / 200.0;

  /// 长按拖动调速的下/上限（TODO-338）。
  static const double longPressDragMinSpeed = 0.5;
  static const double longPressDragMaxSpeed = 4.0;

  /// 把长按拖动的横向位移映射成目标倍速（TODO-338，纯函数供单测）：以 [baseSpeed]
  /// （长按固定加速速）为基准，[dx]（相对长按起点的横向位移，右正左负）按
  /// [longPressDragSpeedPerPixel] 线性加减，clamp 到 [longPressDragMinSpeed]..
  /// [longPressDragMaxSpeed]，再 snap 到 0.1x 步进。向右拖加速、向左减速。
  @visibleForTesting
  static double longPressDragSpeedFor(double baseSpeed, double dx) {
    final double target = (baseSpeed + dx * longPressDragSpeedPerPixel).clamp(
      longPressDragMinSpeed,
      longPressDragMaxSpeed,
    );
    return (target * 10).roundToDouble() / 10;
  }

  @override
  ConsumerState<VideoFushiPage> createState() => _VideoFushiPageState();
}

/// TODO-1059：驱动 media_kit 移动控制条**重启自动隐藏计时**的单发信号。
///
/// 移动端底部按钮栏的 play / 快进 / 快退按钮各按自己的 `onPressed` 执行，media_kit
/// fork 的隐藏 `Timer` 只在整屏 tap 与 seek 时重置，按按钮不重置 → 用户还在按按钮，
/// 控制条已到点自动隐藏，手指落到按钮下方的画面上（误触，用户报「持续点按钮仍自动
/// 隐藏易误触」）。Fushi 在这些按钮按下时 [poke]，fork 侧订阅本信号（经
/// `MaterialVideoControlsThemeData.restartHideTimerSignal`），在控制条可见时取消并重排
/// 隐藏 Timer，续命一个 `controlsHoverDuration`。是 [ChangeNotifier] 的极薄包装：
/// [poke] 仅 `notifyListeners()`，不携带状态，纯边沿触发。
class _RestartHideTimerSignal extends ChangeNotifier {
  void poke() => notifyListeners();
}

/// 把落在字幕字上、但不归查词的触摸单击交还给 media_kit 控制条（两端 theme 的
/// `surfaceTapSignal`）。
class _VideoSurfaceTapSignal extends ChangeNotifier {
  void poke() => notifyListeners();
}

class _VideoOsdMessage {
  const _VideoOsdMessage({
    required this.message,
    this.icon,
    this.progress,
    this.prominent = false,
    this.severity = ToastSeverity.neutral,
    this.backgroundColor,
    this.textColor,
  });

  final String message;
  final IconData? icon;
  final double? progress;

  /// 调用点自带的配色（全局短提示交给本页时带来的，如标签 chip 透传自身颜色）：
  /// 照它画、不配语义图标，与底部 toast 同一约定。
  final Color? backgroundColor;
  final Color? textColor;

  bool get hasCustomColors => backgroundColor != null || textColor != null;

  /// 语义配色。左上角 OSD 此前**没有任何颜色参数**（70 处调用全恒灰），成功与失败
  /// 长得一模一样——包括视频页制卡：`describeMineOutcome` 早就算出了状态，却只被
  /// 拿去选 `prominent` 布尔，颜色信息整个丢掉。与底部 toast 共用同一套语义
  /// （[ToastSeverity]），保持两套通知系统同一门语言。
  final ToastSeverity severity;

  /// TODO-971：突出变体（制卡成功用）。普通 OSD 沿用音量/亮度同款左上角小角标，
  /// 太轻易被忽略；制卡成功这类用户主动操作的确认改成居中、更大字号、停留更久的
  /// 卡片，区别于被动的音量小角标。
  final bool prominent;
}

enum _VideoLevelHudKind { leftBrightness, rightVolume }

class _VideoLevelHudState {
  const _VideoLevelHudState({required this.kind, required this.value});

  final _VideoLevelHudKind kind;
  final double value;
}

/// 播放页怎么建控制器。测试宿主没有 libmpv，真控制器一 [VideoPlayerController.load] 就抛；
/// 要验「交给播放器的是哪条流」「打不开之后」的页面级测试换成不碰原生的替身，用完还原。
@visibleForTesting
VideoPlayerController Function() debugVideoPlayerControllerFactory =
    VideoPlayerController.new;

/// 集成测试钩子（仅测试用）：对当前 [VideoFushiPage] 的 [State] 读播放位置 /
/// 驱动真实播放，验证「退出→再进续播」链路而不暴露页面私有字段。State 以
/// [VideoFushiTestHooks] 形式按接口暴露，测试经 `tester.state` 拿到后 `as` 转型。
@visibleForTesting
abstract class VideoFushiTestHooks {
  /// Loading diagnostics include the in-flight controller before publication.
  String? get debugDiscLoadStage;
  bool get debugHasPendingController;
  bool get debugLoadFailed;
  String? get debugLoadFailureReason;

  /// 页面当前的播放倍速（开片时按持久化键读出的值）。
  double get debugPlaybackSpeed;

  /// 走与倍速菜单 / 快捷键同一条 [_setSpeed] 路径改倍速，并立即落盘（不等防抖）。
  Future<void> debugSetPlaybackSpeed(double speed);

  /// 走与剧集面板 / 上下集同一条远端换集路径（[_loadRemoteEpisode]）载入第 [index] 集。
  Future<void> debugLoadRemoteEpisode(int index);

  /// 走与播放器 EOF 回调同一条路径（[_handlePlaybackCompleted]）处理一次播完，
  /// EOF 时的位置 / 时长由测试给（测试环境没有真实播放器）。
  void debugHandlePlaybackEnded({
    required int positionMs,
    required int durationMs,
  });

  /// 断流后的线路故障转移还在问（[debugHandlePlaybackEnded] 起的那一问没回来）。回来后
  /// 「这一程是否已被取代 / 换线路成没成」的判定与清这个标记在同一个同步段里，所以它
  /// 落下就说明这一问已经处理完——测试据此等，而不是转固定轮数猜。
  bool get debugStreamRouteFailoverInFlight;

  /// 自动连播倒计时剩余秒数；null = 没在倒计时。
  int? get debugAutoAdvanceCountdownSeconds;
  bool get debugVideoFocusAttached;
  bool get debugVideoSurfaceHoldsFocus;
  VideoDiscNavigationState? get debugDiscNavigationState;
  bool get debugDiscMenuActive;
  bool get debugDiscNavigationSupported;
  String? get debugDiscMenuError;
  bool get debugDiscTitleReady;
  String? get debugDiscPlaylistPath;
  String get debugActiveBookUid;
  bool get debugDiscLearningBlocked;

  /// 原盘会话的悬浮控制栏此刻是否显示（菜单阶段）。
  bool get debugDiscSessionBarVisible;
  VideoDiscTrackOwner? get debugDiscTrackOwner;
  String? get debugActiveAudioTrackId;
  String? get debugResolvedDiscSubtitleTrackId;
  String? get debugResolvedDiscAudioTrackId;

  /// 最近一次 [_applyLoad] 收到的字幕判定：外挂路径 / `embedded:<n>` / `off:` / null，
  /// 与随之交出的 cue 条数。载入链（[_loadSingle] 的恢复 / 沿用 / 兜底）的结果，测试
  /// 环境里控制器建不起来也读得到。
  ({String? source, int cueCount})? get debugLastLoadSubtitle;

  /// 每次 [_applyLoad] 交给播放器的网络地址 / 外挂分离音轨 / 起播位置，按发生顺序。
  List<({String? mediaUri, String? audioUrl, int positionMs})>
  get debugStreamLoads;

  /// 走失败页「重试」按钮同一条路径。
  @startsPlayback
  void debugRetryLoad();

  /// 至今弹过的 OSD 文案，按发生顺序。
  List<String> get debugOsdMessages;

  /// 当前一程的本集状态（画质菜单 / 外挂音轨读的就是它）：测试据此摆出「已探到画质档、
  /// 用户锁了某一档」，再看重载之后还剩什么。
  VideoEpisodeState get debugEpisodeState;
  void debugOpenSubtitleSettings();

  /// 播放页交给设置面板的能力槽（与面板拿到的是同一份构造），测试经它走真实回调。
  VideoQuickSettingsHost debugQuickSettingsHost();

  /// 页面当前的字幕外观快照。
  VideoSubtitleStyle get debugSubtitleStyle;

  /// 走弹幕加载完成时的同一入口，供切配置测试检查原始数据是否按新规则重筛。
  void debugSetDanmakuItems(List<VideoDanmakuItem> items);

  List<VideoDanmakuItem> get debugVisibleDanmakuItems;

  /// 不打开原生媒体，只把 [path] 记成当前视频（弹幕按它找同目录 sidecar）。
  void debugSetCurrentVideoPath(String? path);

  /// 走与手动匹配侧栏选中某一集同一条路径。
  Future<void> debugBindDanmakuEpisode(DandanplaySearchEpisode episode);
  VideoFitMode get debugVideoFitMode;
  VideoAsbplayerConfig get debugAsbConfig;

  /// 不打开原生媒体，把 [controller] 当作正在播的播放器挂上（随页面销毁）。
  void debugAttachController(VideoPlayerController controller);
  bool get debugLockWindowAspectRatio;

  /// 走与打开视频同一条路径从库里重填收藏镜像（video-25）。
  Future<void> debugRefreshFavoritedCueCache();

  /// 模拟一次查词落到 [sentence]（[cue] 可空）后刷新浮层收藏星标（与 [_lookupAt] 同一调用）。
  void debugSetLookupSentence(String sentence, AudioCue? cue);

  /// 查词浮层顶部收藏星标当前是否实心。
  bool get debugCurrentSentenceFavorited;

  /// 字幕条 / 跳转列表星标对 [cue] 的判定。
  bool debugIsCueFavorited(AudioCue cue);

  /// 走浮层星标同一条路径收藏 / 取消收藏当前查词句。
  Future<void> debugToggleLookupSentenceFavorite();

  /// 走字幕菜单「关闭字幕」那一行同一条路径（按来源分流）。
  Future<void> debugSelectSubtitleOff();

  /// 当前播放位置（毫秒）；未就绪为 null。
  int? get debugPositionMs;

  /// 直接读取播放器真实播放态，避免测试从控制条图标推断。
  bool get debugIsPlaying;

  /// 当前 controller 读到的内封章节数量。
  int get debugChapterCount;

  /// media_kit 控制条（OSC）当前真实可见性（BUG-2030 的被测真相源）。
  /// 直取 fork 推来的 `_mediaKitControlsVisible`，不是任何镜像。
  bool get debugControlsVisible;

  /// 当前 controller 读到的媒体时长（毫秒）；未就绪为 null/0。
  int? get debugDurationMs;

  /// 播放器此刻是否在缓冲 / 网络流的缓冲深度（秒；非网络流或尚无读数为 null）——
  /// 自适应画质判据的两个输入（BUG-4459），真机取证时逐秒留痕用。
  bool get debugIsBuffering;
  double? get debugNetworkCacheSeconds;

  /// 制卡 GIF/帧的抽取源（YouTube=低分辨率 miningVideoUrl；本地=videoPath）。
  String? get debugMiningSource;

  /// 制卡音频的抽取源（YouTube=audio-only 流；本地/muxed=null→回落 miningSource）。
  String? get debugMiningAudioSource;

  /// 测试直接打开章节侧栏，避免用坐标/私有控件路径模拟点击。
  void debugShowChapterPanel();

  /// 测试直接关掉当前侧栏（与点面板外 barrier 同一路径）。
  void debugHideSidePanel();

  /// 测试直接打开弹幕设置分类（TODO-1376），避免坐标点击设置按钮再切分类。
  void debugOpenDanmakuSettings();

  /// 测试直接打开播放器设置面板的「控制按钮」分类（快捷键设置入口所在）。
  void debugOpenControlsSettings();

  /// 测试直接打开弹幕手动搜索/选集侧栏（TODO-1376）。
  void debugOpenDanmakuMatch();

  /// 开始真实播放（驱动 libmpv），让位置自然前进。
  @startsPlayback
  Future<void> debugPlay();

  /// 暂停 / 绝对 seek（BUG-2108 首次覆盖计时 E2E：拖回重听不计时）。
  Future<void> debugPause();
  Future<void> debugSeekMs(int positionMs);

  /// 在字幕句 [sentence] 的第 [graphemeIndex] 个字上发起查词——与字幕 overlay 点字
  /// 走同一条 `_lookupAt`（暂停、清草稿、锚 cue、推弹窗），供「调整上下文 → 确认
  /// 制卡」这类要真弹窗的取证测试用（禁坐标点击）。
  ///
  /// [anchor] 是被点字的全局矩形，弹窗按它定位；不传时用固定占位矩形（只验查词链路、
  /// 不关心弹窗落点的测试）。官网录屏传真实字形框，弹窗才落在字旁边。
  Future<void> debugLookupAt(
    String sentence,
    int graphemeIndex, {
    Rect? anchor,
  });

  /// 播放器当前音量真值（0..100），滚轮门控取证用（不经 HUD 推断）。
  double? get debugVolume;

  /// BUG-2590 远端内嵌轨回落取证：按服务器流号选内嵌轨（走产品同一条
  /// `_applyRemoteEmbeddedSubtitle`），再读当前字幕源 / cue 数 / libmpv 选中轨。
  Future<void> debugSelectRemoteEmbeddedSubtitle(int streamIndex);
  String? get debugCurrentSubtitleSource;
  int get debugCueCount;
  String? get debugActiveSubtitleTrackId;
  bool get debugGraphicSubtitleActive;

  /// BUG-2648：内嵌文本轨由 libmpv 解码、`sub-text` 回流成可点 cue。
  bool get debugPlayerDecodedSubtitleActive;
  List<int> get debugRemoteEmbeddedStreamIndices;

  /// 副字幕版：按服务器流号把内嵌轨选为**副字幕**（走产品同一条
  /// `_applyRemoteEmbeddedSecondarySubtitle`）；兼容层抽不出时由 libmpv
  /// `secondary-sid` 解码、`secondary-sub-text` 回流成副 cue。
  Future<void> debugSelectRemoteEmbeddedSecondarySubtitle(int streamIndex);

  /// 按路径导入字幕（走「导入字幕文件」/ 桌面 CLI 同一条），设为主 / 副字幕。
  Future<void> debugImportSubtitle(String path, {bool secondary = false});
  String? get debugCurrentSecondarySubtitleSource;
  int get debugSecondaryCueCount;
  bool get debugSecondaryPlayerDecodedSubtitleActive;

  /// 当前是否在输出合成器内 HDR（Windows）。
  bool get debugHdrCompositorActive;

  /// BUG-2691：当前片源是否被识别为需要 DV 重整（libmpv colormatrix 或服务器元数据）
  /// 且本平台画不对——Windows 纹理路径自带重整后恒为 false。
  bool get debugDolbyVisionColorsUnsupported;

  /// 网页站点后端（底层合成，见 video_fushi/web_source.part.dart）：controller 是否跑在
  /// 站点视频上、页面里有没有 `<video>`、站点上报的解码高度。
  bool get debugIsWebBackend;
  bool get debugWebHasVideo;

  /// 网页档本页切的窗口全屏（[_webWindowFullscreen]）。
  bool get debugWebWindowFullscreen;
  int get debugWebVideoHeight;

  /// 在站点页面里求值（取证：页面只留画面的 style 在不在、`<video>` 实际解码尺寸）。
  Future<String?> debugWebEvalJs(String js);

  /// 当前页已缓冲的 YouTube 音画（制卡直裁用的同一条取法，[WebVideoSession.pageMediaClip]）。
  Future<PageMediaClip?> debugWebPageMediaClip(int startMs, int endMs);

  /// 网页档当前的播放方式（「制卡优先」/「画质优先」）；非网页档为 null。
  WebVideoHosting? get debugWebHosting;

  /// 「制卡优先」档截取链路体检（BUG-5893）：纹理桥收到的帧数与最近一帧采样像素。
  Future<WebVideoCaptureStats?> debugWebCaptureStats();
}

// TODO-314：字幕跳转列表不再走 overlay 面板系统，改 push-aside（[_subtitleListVisible]
// / [_videoWithSubtitlePanel]），把画面真挤窄到左侧而非浮层遮挡。故此枚举不再含字幕列表项。
enum _VideoSidePanelKind {
  speed,
  settings,
  // 字幕 / 音频：从设置面板拆出的独立面板（面板切换条上与章节、画质、设置并列；
  // 字幕轨 / 音频轨按钮直接打开它们）。
  subtitle,
  audio,
  // TODO-1351：`subtitleSources` / `audioTracks` 两个「外面浮的轨切换器」已删——字幕轨
  // 收进设置面板「字幕」分类顶部、音频轨收进「音频」分类。TODO-1350：`secondarySubtitleSources`
  // 副字幕浮层也删——副字幕源改内联在「字幕」分类的可展开区里就地切换（不再跳独立窗口）。
  chapters,
  quality,
  // TODO-1376：弹幕手动搜索/选集匹配侧栏。
  danmakuMatch,
  // 观看统计侧栏（2026-11-07，对齐小说统计侧栏）：本次会话秒表 + 暂停键 / 本集位置 /
  // 今天 / 本视频累计。开着**不停表**（[videoStudyClockLocallyCovered]）。
  statistics,
}

class _VideoSidePanelState {
  const _VideoSidePanelState({required this.kind, required this.alignment});

  final _VideoSidePanelKind kind;
  final Alignment alignment;
}

enum _VideoControlPopoverKind { volume, speed }

class _VideoControlPopoverPlacement {
  const _VideoControlPopoverPlacement({
    required this.targetAnchor,
    required this.followerAnchor,
    required this.gapDirection,
  });

  final Alignment targetAnchor;
  final Alignment followerAnchor;

  /// 浮层相对按钮锚点的「让位」方向单位向量（TODO-560）：向上弹为 (0,-1)、向下弹为
  /// (0,1)、向左弹为 (-1,0)、向右弹为 (1,0)。渲染时乘以 gap 得到 [CompositedTransformFollower]
  /// 的 offset，使浮层始终朝画面内侧离开按钮（旧实现只会 (0,-gap) 恒向上）。
  final Offset gapDirection;
}

/// 视频控制条显隐淡入淡出（[_VideoFushiPageState._videoControlsTransitionDuration]）
/// 的桌面档：与 media_kit `controlsTransitionDuration` 的桌面默认 150ms 对齐。
const Duration _kDesktopVideoControlsFade = Duration(milliseconds: 150);

/// 同上的移动档：media_kit 移动端默认 300ms。
const Duration _kMobileVideoControlsFade = Duration(milliseconds: 300);

class _VideoFushiPageState extends ConsumerState<VideoFushiPage>
    with
        DictionaryPageMixin,
        WidgetsBindingObserver,
        MineNoticeHostState<VideoFushiPage>,
        StateResourceScope<VideoFushiPage>
    implements VideoFushiTestHooks, DictionaryCaretHost {
  // 控制条尺寸基线（界面缩放 ×1.0 时的值）。视频页整页被
  // [FushiAppUiScaleNeutralizer] 中和回 scale=1.0（保证 WebView 查词坐标一致），
  // 故 media_kit 控制条不会自动吃全局「界面大小」——这些基线再乘 [_videoUiScale]
  // 暴露成下面的实例 getter，让顶/底栏图标、按钮条高度、播放键与查词弹窗同一口径
  // 随界面缩放一起放大缩小（TODO-067）。
  static const double _videoButtonBarHeightBase = 56;

  /// Apple 桌面底部：玻璃胶囊一行、进度条一行，以及两行合计高。
  static const double _videoAppleCapsuleHeightBase = 48;
  static const double _videoAppleSeekLaneHeightBase = 36;
  static const double _videoAppleBarGapBase = 8;
  static const double _videoAppleDesktopBarHeightBase =
      _videoAppleCapsuleHeightBase +
      _videoAppleBarGapBase +
      _videoAppleSeekLaneHeightBase;

  /// Apple 胶囊里一颗按钮的命中区边长：字形 + 16，触屏不小于 48。
  double _appleButtonExtent(double glyph, {required bool desktop}) => math.max(
    glyph + 16 * _videoUiScale,
    desktop ? 0 : kMinInteractiveDimension,
  );
  static const double _videoControlIconSizeBase = 32;
  static const double _videoPlayPauseIconSizeBase = 36;
  static const double _videoControlTitleFontSizeBase = 16;

  /// 按钮条触摸高度，随界面大小缩放（TODO-067）。基线按设计系统取
  /// （[_VideoChromeSkin.buttonBarHeightBase]）。
  double get _videoButtonBarHeight =>
      _chromeSkin.buttonBarHeightBase(this) * _videoUiScale;

  /// M3E 底栏 / 顶栏胶囊高（2026-10-06 遮挡最小化重做）：40 按钮 + 上下各 4 = 48。
  static const double _videoM3eButtonBarHeightBase = 48;

  /// 顶/底栏控制图标尺寸，随界面大小缩放（TODO-067）。与查词弹窗 ×appUiScale 同口径。
  /// 基线按设计系统取（[_VideoChromeSkin.controlIconSizeBase]）。
  double get _videoControlIconSize =>
      _chromeSkin.controlIconSizeBase * _videoUiScale;

  /// 中央播放/暂停键尺寸，随界面大小缩放（TODO-067）。基线按设计系统取
  /// （[_VideoChromeSkin.playPauseIconSizeBase]）。
  double get _videoPlayPauseIconSize =>
      _chromeSkin.playPauseIconSizeBase * _videoUiScale;

  static const double _videoAppleControlIconSizeBase = 24;
  static const double _videoApplePlayPauseIconSizeBase = 32;

  /// 播放器 chrome 的设计系统契约（[_VideoChromeSkin]：M3E 浮动工具栏 / Apple
  /// 方案 C）。两套之间的取值与控件差异都在契约里，页面不按设计系统分支。
  _VideoChromeSkin get _chromeSkin => _VideoChromeSkin.of(context);

  /// Apple：底栏玻璃胶囊把按钮行与进度条整体抬离播放区底边的量（胶囊离底
  /// [kVideoAppleChromeEdgeInset]，按钮行下沿再高出胶囊下沿
  /// [kVideoAppleCapsuleBottomPadding]）。移动端本就有 [_videoBottomChromeBaseline]，
  /// 只补差额。MD3 / mini 档（没有底栏、也就没有胶囊）恒 0。
  ///
  /// 这个量必须同时进**控制条 theme** 与所有「按进度条几何推导」的地方（字幕避让、
  /// 章节刻度、缩略图预览、自动连播卡），否则字幕会压进抬高后的进度条——桌面加在
  /// 按钮行高上（桌面几何以按钮行高为基准），移动端加在离底基线上，见
  /// [_videoGeometryButtonBarLift] / [_videoGeometryBottomBaseline]。
  ///
  /// 2026-10-05 起 MD3 也是浮动底栏（M3E 浮动工具栏：每簇一枚胶囊、贴按钮行底，
  /// [videoM3eFloatingBarStyle]），胶囊离底 [_videoM3eFloatingEdgeInset]，同一条
  /// 抬升口径——不另开第二套几何。
  double get _floatingChromeBottomLift {
    if (!_controlsDensity.showBottomButtonBar) return 0;
    final double target = _chromeSkin.floatingBottomInset;
    return _isDesktopVideoControls
        ? target
        : math.max(0, target - _videoBottomChromeBaseline);
  }

  /// M3E 浮动工具栏离播放区底边的距离（胶囊下沿到画面底边）：与阅读器 / 漫画的
  /// 共享浮动工具栏同一个窗口边距。
  static const double _videoM3eFloatingEdgeInset =
      kFushiFloatingToolbarEdgeMargin;

  /// M3E 浮动工具栏左右离播放区边缘的距离（胶囊外缘）。共享浮动工具栏的窗口边距，
  /// 也恰是 media_kit 默认的按钮行左右边距，桌面按钮行几何因此不变。
  static const double _videoM3eFloatingSideInset =
      kFushiFloatingToolbarEdgeMargin;

  /// 进度条几何推导里桌面「按钮行高」要叠加的抬升（见 [_floatingChromeBottomLift]）。
  ///
  /// M3E 桌面另加 [_videoM3eDesktopTrackRaise]：细轨被抬到底栏小胶囊上方（轨道中线
  /// 比按钮行上沿高这么多），章节刻度 / 缩略图预览 / 自动连播卡 / 字幕避让跟着同一
  /// 个量走，不另开几何。
  double get _videoGeometryButtonBarLift => _isDesktopVideoControls
      ? _floatingChromeBottomLift + _videoM3eDesktopTrackRaise
      : 0;

  /// M3E 桌面细轨中线高出按钮行上沿的量（[_VideoChromeSkin.desktopTrackRaise]；
  /// Apple 为 0）。
  double get _videoM3eDesktopTrackRaise => _chromeSkin.desktopTrackRaise(this);

  /// 进度条几何推导里移动端的离底基线（[_videoBottomChromeBaseline] + 抬升）。
  double get _videoGeometryBottomBaseline =>
      _videoBottomChromeBaseline +
      (_isDesktopVideoControls ? 0 : _floatingChromeBottomLift);

  /// 进度条左右内缩：MD3 = media_kit 默认 16；Apple = 胶囊外边距 + 胶囊内边距，
  /// 轨道落在玻璃胶囊里面。章节刻度 / 缩略图预览层与它同源。
  ///
  /// M3E：轨道比底栏胶囊外缘（[_videoM3eFloatingSideInset]）再内缩
  /// [_videoM3eSeekLaneOverhang]，与左下 / 右下胶囊里第一个 / 最后一个按钮大致对齐。
  ///
  /// Apple 触屏（方案 C）：进度条一行两端是时间，轨道再让出时间标签的宽
  /// （[_VideoAppleChrome._appleTouchTimeLabelReserve]）。Apple 桌面进度条在底部条
  /// 行内，不读本值。
  double get _videoSeekBarSideInset => _chromeSkin.seekBarSideInset(this);

  /// M3E 进度条轨道相对底栏胶囊外缘的内缩量（随界面缩放）。
  double get _videoM3eSeekLaneOverhang =>
      8 * _videoUiScale * _controlsDensityScale;

  /// M3E 桌面进度条轨道中线离进度条热区容器底缘的距离：容器被下压 overlap 骑在
  /// 按钮行上沿，轨道再抬 10 × 缩放，细轨落在底栏小胶囊上方、手柄不压胶囊。
  double get _videoM3eDesktopTrackBottomInset =>
      _videoDesktopSeekBarButtonBarOverlap * _controlsDensityScale +
      _videoM3eDesktopTrackRaise;

  /// 进度条热区容器底缘离控制条区域底边的高度（BUG-3062）：移动端主题的
  /// `seekBarMargin.bottom` 与所有叠在进度条上的兄弟层都读它，见
  /// [videoSeekBarContainerBottom]。值已乘密度档缩放。
  double get _videoSeekBarContainerBottom {
    final double d = _controlsDensityScale;
    return videoSeekBarContainerBottom(
      isDesktop: _isDesktopVideoControls,
      buttonBarHeight: _videoButtonBarHeight * d,
      seekBarButtonGap: _videoSeekBarButtonGap * d,
      floatingLift: _floatingChromeBottomLift,
      bottomChromeBaseline: _videoBottomChromeBaseline,
      bottomSystemInset: _videoBottomSystemInset(),
      desktopButtonBarOverlap: _videoDesktopSeekBarButtonBarOverlap * d,
    );
  }

  /// 进度条**可见轨道中线**离控制条区域底边的高度（BUG-3062）：热区容器底缘 +
  /// 轨道在容器里的中线。章节刻度、缩略图预览、自动连播卡、M3E 暗角、Apple 玻璃
  /// 胶囊全部从这里取，与真实画出来的轨道同一个几何来源。
  ///
  /// 两套设计系统的轨道画法不同，中线由契约给（[_VideoChromeSkin.seekTrackCenter]）。
  double get _videoSeekBarTrackCenter => _chromeSkin.seekTrackCenter(this);

  /// M3E 控件显示时的底部暗角高度（[VideoM3eBottomScrim]，只为压住高亮画面让白字
  /// 不发虚）：到进度条轨道上方 16 × 缩放为止，不超过进度条热区上缘——字幕避让
  /// （[_subtitleControlsBottomReserve]）按热区上缘 + 呼吸间距算，暗角因此恒在避让
  /// 线以下、绝不压字幕。Apple 不画（[_VideoChromeSkin.bottomScrimHeight]）。
  double _m3eBottomScrimHeight() => _chromeSkin.bottomScrimHeight(this);

  /// M3E 暗角高度本体（[_m3eBottomScrimHeight]）；mini 档返回 0（不画）。
  double _bottomScrimHeightOverTrack() {
    if (!_controlsDensity.showBottomButtonBar) return 0;
    final double d = _controlsDensityScale;
    final double s = _videoUiScale * d;
    final double barHeight = _videoButtonBarHeight * d;
    final double trackCenter = _videoSeekBarTrackCenter;
    final double hitTop =
        _videoSeekBarContainerBottom + _activeSeekBarContainerHeight * d;
    if (!_controlsDensity.showSeekBar) {
      return _floatingChromeBottomLift + barHeight + 16 * s;
    }
    return math.min(trackCenter + 16 * s, hitTop);
  }

  /// Apple：底栏按钮行左右内缩（胶囊外边距 + 8）。
  static const double _videoAppleButtonBarSideInset =
      kVideoAppleChromeEdgeInset + 8;

  /// 移动控制条底部留白基线（BUG-184）：进度条 / 底部按钮条不贴屏幕物理底边。
  ///
  /// media_kit 的 [MaterialVideoControlsThemeData] 构造器把 `seekBarMargin` 默认成
  /// [EdgeInsets.zero]、`bottomButtonBarMargin` 默认成只有左右无底部（与导出常量
  /// [kDefaultMaterialVideoControlsThemeData] 那套含 `bottom: 42` 的留白不同）。本页
  /// 直接 new 主题、未传这两个 margin 时，进度条会落在 `bottom: 0` 紧贴屏幕最底——
  /// 在 Android 上看起来「进度条在最下面」（被手势条/物理边缘吞掉，非控制条惯例位置）。
  /// 这个基线把进度条与按钮条整体抬离最底，再叠加 [_videoBottomSystemInset] 的系统
  /// 导航栏/手势栏 inset。
  ///
  /// TODO-740：原值 24 是叠加在系统手势安全区（[_videoBottomSystemInset]）之上的固定
  /// 额外留白，偏大，控制底栏离屏幕底端太远（YouTube/B 站只让系统手势安全区不加大基线）。
  /// 降到 8（极小呼吸距离、非 0 保守）：系统手势安全区仍由 [_videoBottomSystemInset]
  /// 独立兜底（不回归 BUG-184 手势条吞进度条），字幕避让走 [_subtitleControlsBottomReserve]
  /// 把本基线作为加总项之一，进度条下移字幕同步下移、相对关系不变（不遮挡）。
  static const double _videoBottomChromeBaseline = 8;

  /// 移动控制条进度条与底部按钮条之间的竖直间距基线（TODO-156/BUG-217）。media_kit
  /// 把进度条与底部按钮条放在**同一个** `Stack(alignment: bottomCenter)`，两者都按
  /// `bottom` 对齐；本页原先把 `seekBarMargin.bottom` 与 `bottomButtonBarMargin.bottom`
  /// 设成同一基线 → 进度条落到按钮条同一基线上、与按钮重叠（手机上「按钮没在进度条
  /// 下面」）。把 `seekBarMargin.bottom` 抬高 = 按钮条高 + 本间距，让进度条整体落在
  /// 按钮条上方。随界面大小缩放（[_videoUiScale]）。
  static const double _videoSeekBarButtonGapBase = 8;

  /// 移动控制条进度条触摸热区高度基线（TODO-157/BUG-218）。media_kit 默认
  /// `seekBarContainerHeight=36`，对准才滑得到；抬高扩大可命中热区。随界面缩放。
  /// 热区向上长（[_mobileControlsTheme] 把进度条整体抬到按钮条上方），不向下侵入
  /// 系统边缘手势区。TODO-971：原 52×缩放 的透明命中带过大，吞掉轨道上方一大片
  /// 区域的底部点击；收窄到 40（仍高于 media_kit 默认 36，保留易命中），缩短透明
  /// 命中带又不丢可命中性。
  static const double _videoSeekBarContainerHeightBase = 40;

  /// 移动控制条进度条拖动滑块尺寸基线（TODO-157/BUG-218）。media_kit 默认 12.8；
  /// 抬高让滑块更易对准。随界面缩放。
  static const double _videoSeekBarThumbSizeBase = 18;

  /// 移动控制条进度条轨道高度基线（TODO-157/BUG-218）。media_kit 默认 2.4；抬高让
  /// 轨道更醒目、更易滑。随界面缩放。
  static const double _videoSeekBarTrackHeightBase = 5;

  /// 字幕避让骑在可见进度条**轨道上缘**之上的呼吸间距基线（TODO-568）。media_kit 的
  /// 可见进度条轨道贴在触摸热区容器底缘（`bottomCenter`），轨道上方是大片透明命中区；
  /// reserve 抬到「轨道上缘 + 本间距」让字幕底缘恰骑进度条上方一点点（不被遮、也不像
  /// 旧版用整段热区高那样顶飞 ~47×缩放 的空白）。随界面缩放。
  static const double _videoSubtitleSeekBarBreathingBase = 8;

  /// **桌面**控制条进度条触摸热区高度（BUG-1224）。桌面 theme 此前不覆盖
  /// `seekBarContainerHeight`、吃 media_kit fork 的构造器默认 36；现在显式传同一个值，
  /// 让「控制条实际用的热区高」与「字幕避让算的热区高」是同一个真相源，不再靠猜 fork
  /// 默认值（fork 改默认值 → 避让会跟着漂，本 bug 的隐蔽处之一）。取值仍是 36 且**不随
  /// 缩放**，与改动前的桌面渲染逐像素一致（本次只修避让，不动控制条外观）。
  static const double _videoDesktopSeekBarContainerHeight = 36;

  /// **桌面**进度条被向下压、骑到按钮行上沿的重叠量（BUG-1224）。media_kit fork 桌面
  /// 控制条用 `Transform.translate` 把进度条整体下压这么多，于是它 36px 高的透明触摸热区
  /// 只有下半截落在按钮行里、上半截（36 − 16 = 20px）探出到按钮行**上方**——正是字幕
  /// 底缘所在处。fork 侧已把这个量提成主题字段 `seekBarBottomButtonBarOverlap`（默认同为
  /// 16），本值同时喂给 theme 和字幕避让，两边不会各自漂。不随缩放（与 fork 原常量一致）。
  static const double _videoDesktopSeekBarButtonBarOverlap = 16;

  static const double _videoControlPopoverGapBase = 8;

  /// 进度条与按钮条竖直间距，随界面大小缩放（TODO-156）。
  double get _videoSeekBarButtonGap =>
      _videoSeekBarButtonGapBase * _videoUiScale;

  /// 进度条触摸热区高度，随界面大小缩放（TODO-157）。**移动** theme 用。
  double get _videoSeekBarContainerHeight =>
      _videoSeekBarContainerHeightBase * _videoUiScale;

  /// 当前平台控制条**实际生效**的进度条触摸热区高度（BUG-1224）：桌面 theme 传
  /// [_videoDesktopSeekBarContainerHeight]（36，不随缩放），移动 theme 传
  /// [_videoSeekBarContainerHeight]（40×缩放）。字幕避让必须按**这个**值算，用错平台的
  /// 值就会算出错的热区上缘、字幕重新压进 seek 命中区。
  double get _activeSeekBarContainerHeight => _isDesktopVideoControls
      ? _videoDesktopSeekBarContainerHeight
      : _videoSeekBarContainerHeight;

  /// 当前平台进度条骑按钮行上沿的重叠量（BUG-1224）：桌面 =
  /// [_videoDesktopSeekBarButtonBarOverlap]；移动端进度条被 `seekBarMargin.bottom` 整体
  /// 抬到按钮行**上方**、不下压，故为 0。
  double get _activeSeekBarButtonBarOverlap =>
      _isDesktopVideoControls ? _videoDesktopSeekBarButtonBarOverlap : 0;

  /// 进度条拖动滑块尺寸，随界面大小缩放（TODO-157）。Apple 下没有滑块（iOS 26
  /// 的 scrubber 靠按住时加粗轨道反馈，见 [_videoAppleSeekBarActiveHeightBase]）。
  double get _videoSeekBarThumbSize =>
      _chromeSkin.seekBarThumbSizeBase * _videoUiScale;

  /// 进度条轨道高度，随界面大小缩放（TODO-157）。Apple 下是 iOS 26 的 4pt 细轨。
  double get _videoSeekBarTrackHeight =>
      _chromeSkin.seekBarTrackHeightBase * _videoUiScale;

  static const double _videoAppleSeekBarTrackHeightBase = 4;

  /// Apple：按住 / 悬停进度条时轨道加粗到的高度（iOS 26 scrubber）。
  static const double _videoAppleSeekBarActiveHeightBase = 10;

  /// 字幕避让骑在进度条轨道上缘之上的呼吸间距，随界面大小缩放（TODO-568）。
  double get _videoSubtitleSeekBarBreathingGap =>
      _videoSubtitleSeekBarBreathingBase * _videoUiScale;

  static const Duration _videoDoubleClickInterval = Duration(milliseconds: 400);
  static const double _videoDoubleClickSlop = 48;

  /// 章节刻度层（TODO-432）淡入淡出时长：对齐 media_kit 控制条默认
  /// `controlsTransitionDuration`（300ms，本页未覆盖），使刻度与 seek bar 同步显隐。
  static const Duration _videoChromeFadeDuration = Duration(milliseconds: 300);

  /// 控制条唤醒 / 续命信号，[_pokeControlsVisible] 的唯一出口（见
  /// [_RestartHideTimerSignal]）。两端 fork 都订阅它：移动端（TODO-1059，
  /// `restartHideTimerSignal`）只在控制条可见时续命隐藏 Timer；桌面端（BUG-2453，
  /// `wakeSignal`）等价于一次 hover——唤起并重排隐藏 Timer。随本 State dispose 释放。
  final _RestartHideTimerSignal _restartHideTimerSignal =
      _RestartHideTimerSignal();

  /// 「按住控制条」：两端 fork 的 `holdVisible` 订阅它，为 true 期间指针离开（桌面：
  /// 盖在控制条上的东西让 media_kit 的 MouseRegion 立刻 onExit）与自动隐藏 Timer 都
  /// 不再收起控制条；放开后控制条按 hover 重新倒计时。唯一写入点 [_syncControlsHold]，
  /// 由下面的来源合成：
  /// - [_controlsHoldMenuOpen]：「⋯」溢出菜单开着——菜单路由的 barrier 盖住控制条，
  ///   否则菜单锚定的「⋯」按钮连同整条控制条在菜单弹出的同一帧消失；
  /// - [_controlsHoldJumpPanel]：「跳转记录」面板开着——面板期间控制条保持显示
  ///   （所有者 2026-11-02 定稿：面板与进度条刻度对照着看）；
  /// - [_controlsHoldPopoverPress]：音量 / 倍速轻浮层里有指针按着（拖滑条，BUG-4250）
  ///   ——拖动发的是 move 不是 hover，没有任何东西续命，控制条到点淡出、浮层随之关掉；
  /// - [_episodeListVisible]：选集面板开着——面板贴着播放条上沿，播放条跟着留住。
  final ValueNotifier<bool> _controlsHeld = ValueNotifier<bool>(false);
  bool _controlsHoldMenuOpen = false;
  bool _controlsHoldJumpPanel = false;
  bool _controlsHoldPopoverPress = false;

  /// 选集面板最近一次排版的高度（[FushiHeightReporter] 上报），字幕据此抬到面板上方。
  double _episodePanelHeight = 0;

  /// 悬停在跟随顶栏的制卡提示、角标等浮层上，详见 [_holdTopChrome]。
  final Set<Object> _topChromeHolds = <Object>{};

  /// Apple 桌面行内进度条拖动中（[_VideoAppleChrome._appleInlineSeekLaneContent]）：
  /// 那条进度条不在 fork 控制条状态里，拖动期间由这里按住控制条。
  bool _controlsHoldSeekDrag = false;

  static const double _volumeStep = 5.0;

  /// media_kit 移动控制条竖滑（左=亮度 / 右=音量）的灵敏度（TODO-172/BUG-230）。
  /// media_kit 公式是 `value -= delta.dy / verticalGestureSensitivity`——值越大越
  /// 不敏感。其默认 100（满量程仅需约 100px 竖向拖动，太敏感，轻轻一划就拉满 / 归零）。
  /// 抬到 320（灵敏度降到约 1/3，满量程约需 320px 拖动），符合用户「太灵敏」反馈。
  /// 仅移动端有此竖滑手势，传给 [_mobileControlsTheme]；桌面 [_desktopControlsTheme]
  /// 无此手势、不设此参数（诚实降级）。
  static const double _videoVerticalGestureSensitivity = 320.0;

  // TODO-916 症状① / BUG-1485：移动控制条横滑 seek（仅移动端有此手势，桌面走鼠标拖
  // 进度条 + 键盘 seek 键 085/090，不接横滑）。像素→时间的换算**不再**用 media_kit 的
  // `horizontalGestureSensitivity`（那条公式按视频总时长比例换算，2 小时的片子每像素
  // 7.2 秒，一拽就起飞），改由 [VideoHorizontalSeekGesture] 这个纯函数模型接管，档位
  // 走用户设置 `_asbConfig.dragSeekSensitivity`。接线见 [_mobileControlsTheme]，HUD
  // 文本格式见 [VideoSeekIndicatorLabel]。

  // TODO-057: 视频左半区竖滑调屏幕亮度、右半区竖滑调音量。手势 + 指示器复用
  // media_kit 移动控制条竖滑手势接线见 [_mobileControlsTheme]；亮度落设备背光经
  // 此 controller 且诚实门控，音量是播放器能力，不跟随亮度能力门控。
  final ScreenBrightnessController _brightness =
      ScreenBrightnessController.instance;

  /// 进入视频时的系统屏幕亮度快照（移动端）。退出播放器 [restore] 写回，防止把
  /// 用户系统亮度永久留在拖动后的值（iOS 系统级亮度尤其要还原）。null=尚未取到。
  double? _enterBrightness;

  int get _asbSeekMs => _asbConfig.seekMs;
  int get _asbLongSeekMs => _asbConfig.longSeekMs;
  double get _speedStep => _asbConfig.speedStep;

  ColorScheme _videoChromeColorScheme(BuildContext context) =>
      Theme.of(context).colorScheme;

  // 播放器 chrome 前景固定亮色体系（UI 巡检 PR-4 P1）：控制条 / 顶栏 / 底栏时间 /
  // 侧浮条 / 章节刻度压在 media_kit fork 的**固定深色 scrim** 上（播放器表面固定
  // 深色 OSD 体系，不随 colorScheme），前景必须固定亮色——此前跟随 cs.primary /
  // cs.onSurface，浅色 / eink 主题下黑压黑。深色主题下取值与旧实现一致（视觉不变）。
  // 单一真相源在 [video_chrome_colors.dart]（纯函数，测试同源）。

  /// chrome 中性前景（标题 / 时间 / 章节刻度）：固定近白，见
  /// [videoChromeNeutralForeground]。
  static const Color _videoChromeNeutralFg = videoChromeNeutralForeground;

  /// chrome 强调色（按钮 / 进度条 / 滑块）：恒亮 tone 的 primary，见
  /// [videoChromeAccentColor]。
  ///
  /// Apple 设计系统下恒白（AVKit：按钮字形、已播放进度、时间都是白色 label，强调色
  /// 不上播放器 chrome——玻璃 + 白字才是 iOS 26 的播放控件）。
  Color _videoChromeAccent(ColorScheme cs) => _chromeSkin.chromeAccent(cs);

  /// chrome 按钮字形 / 标注的前景（底栏 ±Ns、逐帧、media_kit 自带按钮——都在悬浮
  /// 胶囊里）：与 [VideoM3eIconButton] 同一前景。M3E 走胶囊前景
  /// （[videoM3eChromeForegroundOf]：深色近白、日间近黑、墨水屏白，跟随 app 的
  /// 日间 / 深色模式，2026-10-14）；Apple 恒白（玻璃 + 白字）。强调色只留给播放键、
  /// 进度已播段 / 手柄与开关的「开」态（2026-10-06，shishamo「悬浮色彩有点怪」）。
  /// 直接压在画面上、没有胶囊垫底的裸图标不走这里（见 layout.part 的侧浮单钮）。
  Color _videoChromeButtonForeground(ColorScheme cs) =>
      _chromeSkin.buttonForeground(context);

  /// 音量 / 倍速浮层的配色：M3E（非墨水屏）取无色相中性方案
  /// （[videoM3eNeutralChromeScheme]，与悬浮胶囊同一表面）；Apple / 墨水屏仍跟主题。
  ColorScheme _videoPopoverColorScheme(BuildContext context) =>
      _chromeSkin.popoverColorScheme(context, _videoChromeColorScheme(context));

  /// 顶栏标题字号，随界面大小缩放（TODO-067），与图标按钮同口径。
  double get _videoControlTitleFontSize =>
      _videoControlTitleFontSizeBase * _videoUiScale;

  /// 顶栏标题样式：中性前景固定近白（chrome 固定亮色体系，不随 colorScheme）。
  ///
  /// Apple：iOS 26 播放器标题是 15pt semibold 白字（headline 档），比 MD3 的 16
  /// 常规字重更紧凑、更有层级。
  TextStyle _videoControlTitleStyle() => _chromeSkin.titleStyle(this);

  Color _subtitleShadowColor(ColorScheme cs) => cs.shadow;
  // TODO-1059 方案A：字幕盒默认底色不再跟随主题 `surface`（浅色主题下近白 → 字幕
  // 背景泛白违和），改用固定半透明黑 [kDefaultSubtitleBackgroundColor]。仅当
  // 用户未显式选背景色（[VideoSubtitleStyle.backgroundColor]==null）时作为默认色
  // 喂进 [VideoSubtitleStyle.resolveBackgroundColor]；显式选过的颜色仍逐字尊重。
  Color _subtitleBackgroundColor(ColorScheme cs) =>
      kDefaultSubtitleBackgroundColor;
  double get _videoUiScale => appModel.themeNotifier.appUiScale;

  /// OSD（音量 / 亮度 / 通知卡、横滑跳转提示、制卡队列角标、小窗圆钮）的底色。
  ///
  /// M3E（非墨水屏）与悬浮胶囊同一枚与 app 同亮度的表面（[videoM3eFloatingColor]）
  /// ——此前取 inverseSurface，日间模式下是深色、深色模式下反而是浅色，和旁边的
  /// 胶囊 / 面板正好反着来（2026-10-14 用户：播放器不吃日间 / 深色模式）。
  /// Apple / 墨水屏保持 inverseSurface 自配对。
  Color _osdSurfaceColor(ColorScheme cs) => _chromeSkin.osdSurface(context, cs);

  /// OSD 前景，与 [_osdSurfaceColor] 同一判据自配对。
  Color _osdTextColor(ColorScheme cs) => _chromeSkin.osdForeground(context, cs);

  @override
  int? get debugPositionMs => _controller?.positionMs;

  @override
  bool get debugIsBuffering => _controller?.isBuffering ?? false;

  @override
  double? get debugNetworkCacheSeconds =>
      _controller?.networkCacheSeconds.value;

  @override
  bool get debugIsWebBackend => _controller?.isWebBackend ?? false;

  @override
  bool get debugWebHasVideo => _driver.debugSitePlayerMode;

  @override
  bool get debugWebWindowFullscreen => _driver.inWindowFullscreen;

  @override
  int get debugWebVideoHeight => _driver.debugVideoHeight;

  @override
  Future<String?> debugWebEvalJs(String js) => _driver.debugEvalJs(js);

  @override
  Future<PageMediaClip?> debugWebPageMediaClip(int startMs, int endMs) =>
      _driver.debugPageMediaClip(startMs, endMs);

  @override
  WebVideoHosting? get debugWebHosting => _driver.debugWebHosting;

  @override
  Future<WebVideoCaptureStats?> debugWebCaptureStats() =>
      _driver.debugWebCaptureStats();

  @override
  Future<void> debugSelectRemoteEmbeddedSubtitle(int streamIndex) async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) throw StateError('no controller');
    await _driver.subtitleRoute.debugApplyRemoteEmbeddedTrack(
      controller,
      streamIndex,
      secondary: false,
    );
  }

  @override
  String? get debugDiscLoadStage =>
      (_controller ?? _pendingController)?.discLoadStage;
  @override
  bool get debugHasPendingController => _pendingController != null;
  @override
  bool get debugVideoFocusAttached => _videoFocusNode.context != null;
  @override
  bool get debugVideoSurfaceHoldsFocus => _videoFocusNode.hasPrimaryFocus;
  @override
  bool get debugLoadFailed => _failed;

  @override
  double get debugPlaybackSpeed => _playbackSpeed;

  @override
  Future<void> debugSetPlaybackSpeed(double speed) async {
    await _setSpeed(speed);
    await _flushPersistedVideoSpeed();
  }

  @override
  // Reuse the localized UI reason, never expose the raw caught exception/path.
  String? get debugLoadFailureReason => _failed ? _failReason : null;

  @override
  Future<void> debugLoadRemoteEpisode(int index) =>
      _driver.debugOpenEpisode(index);

  @override
  void debugHandlePlaybackEnded({
    required int positionMs,
    required int durationMs,
  }) => _handlePlaybackEnded(positionMs: positionMs, durationMs: durationMs);

  @override
  bool get debugStreamRouteFailoverInFlight => _streamRouteFailoverInFlight;
  @override
  int? get debugAutoAdvanceCountdownSeconds =>
      _autoAdvanceCountdownNotifier.value;

  @override
  VideoDiscNavigationState? get debugDiscNavigationState =>
      (_controller ?? _pendingController)?.discNavigationState;
  @override
  bool get debugDiscMenuActive =>
      (_controller ?? _pendingController)?.discMenuActive ?? false;
  @override
  bool get debugDiscNavigationSupported =>
      (_controller ?? _pendingController)?.discNavigationSupported ?? false;
  @override
  String? get debugDiscMenuError =>
      (_controller ?? _pendingController)?.discMenuError;
  @override
  bool get debugDiscTitleReady =>
      (_controller ?? _pendingController)?.discTitleReady ?? false;
  @override
  String? get debugDiscPlaylistPath =>
      (_controller ?? _pendingController)?.selectedDiscPlaylistPath;
  @override
  String get debugActiveBookUid => _activeBookUid;
  @override
  bool get debugDiscLearningBlocked => _discLearningBlocked;
  @override
  bool get debugDiscSessionBarVisible => _discMenuChromeVisible.value;
  @override
  VideoDiscTrackOwner? get debugDiscTrackOwner =>
      (_controller ?? _pendingController)?.discTrackOwner;
  @override
  String? get debugActiveAudioTrackId =>
      (_controller ?? _pendingController)?.activeAudioTrackId;
  @override
  ({String? source, int cueCount})? get debugLastLoadSubtitle =>
      _debugLastLoadSubtitle;
  @override
  List<({String? mediaUri, String? audioUrl, int positionMs})>
  get debugStreamLoads => _debugStreamLoads;
  @override
  @startsPlayback
  void debugRetryLoad() => _retryLoad();
  @override
  List<String> get debugOsdMessages => _debugOsdMessages;
  @override
  VideoEpisodeState get debugEpisodeState => _episode;
  @override
  VideoQuickSettingsHost debugQuickSettingsHost() =>
      _buildVideoQuickSettingsHost();

  @override
  VideoSubtitleStyle get debugSubtitleStyle => _subtitleStyle;

  @override
  void debugSetDanmakuItems(List<VideoDanmakuItem> items) =>
      _danmakuController.replaceItems(items);

  @override
  List<VideoDanmakuItem> get debugVisibleDanmakuItems =>
      _danmakuController.visibleItems;

  @override
  void debugSetCurrentVideoPath(String? path) => _currentVideoPath = path;

  @override
  Future<void> debugBindDanmakuEpisode(DandanplaySearchEpisode episode) =>
      _bindDanmakuEpisode(episode);

  @override
  VideoFitMode get debugVideoFitMode => _videoFitMode;

  @override
  VideoAsbplayerConfig get debugAsbConfig => _asbConfig;

  @override
  void debugAttachController(VideoPlayerController controller) =>
      setState(() => _controller = controller);

  @override
  bool get debugLockWindowAspectRatio => _lockWindowAspectRatio;

  @override
  Future<void> debugRefreshFavoritedCueCache() => _refreshFavoritedCueCache();

  @override
  void debugSetLookupSentence(String sentence, AudioCue? cue) {
    _lastLookupSentence = sentence;
    _lastLookupCue = cue;
    _lastLookupOrigin = VideoLookupTextOrigin.subtitle;
    _refreshVideoSentenceFavorite();
  }

  @override
  bool get debugCurrentSentenceFavorited => _currentVideoSentenceIsFavorited;

  @override
  bool debugIsCueFavorited(AudioCue cue) => _isCueFavorited(cue);

  @override
  Future<void> debugToggleLookupSentenceFavorite() =>
      _toggleFavoriteSentenceForVideo();

  @override
  void debugOpenSubtitleSettings() =>
      _showPlayerSettings(initialCategory: 'subtitle');
  @override
  Future<void> debugSelectSubtitleOff() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) throw StateError('video controller is not ready');
    await _driver.subtitleRoute.turnOffPrimary(controller);
  }

  @override
  String? get debugCurrentSubtitleSource => _currentSubtitleSource;

  @override
  int get debugCueCount => _controller?.cues.length ?? 0;

  @override
  String? get debugActiveSubtitleTrackId => _controller?.activeSubtitleTrackId;
  @override
  String? get debugResolvedDiscSubtitleTrackId =>
      (_controller ?? _pendingController)?.resolvedDiscSubtitleTrackId;
  @override
  String? get debugResolvedDiscAudioTrackId =>
      (_controller ?? _pendingController)?.resolvedDiscAudioTrackId;

  @override
  bool get debugGraphicSubtitleActive =>
      _controller?.isPlayerRenderedSubtitleActive ?? false;

  @override
  bool get debugPlayerDecodedSubtitleActive =>
      _controller?.isPlayerDecodedTextSubtitleActive ?? false;

  @override
  Future<void> debugSelectRemoteEmbeddedSecondarySubtitle(
    int streamIndex,
  ) async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) throw StateError('no controller');
    await _driver.subtitleRoute.debugApplyRemoteEmbeddedTrack(
      controller,
      streamIndex,
      secondary: true,
    );
  }

  @override
  Future<void> debugImportSubtitle(
    String path, {
    bool secondary = false,
  }) async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) throw StateError('no controller');
    await _driver.subtitleRoute.remoteControlImport(
      _playbackRemote,
      controller,
      path,
      secondary: secondary,
    );
  }

  @override
  String? get debugCurrentSecondarySubtitleSource =>
      _currentSecondarySubtitleSource;

  @override
  int get debugSecondaryCueCount => _controller?.secondaryCues.length ?? 0;

  @override
  bool get debugSecondaryPlayerDecodedSubtitleActive =>
      _controller?.isSecondaryPlayerDecodedTextSubtitleActive ?? false;

  @override
  bool get debugHdrCompositorActive =>
      _controller?.hdrCompositorActive.value ?? false;

  @override
  bool get debugDolbyVisionColorsUnsupported =>
      _controller?.dolbyVisionColorsUnsupportedNotifier.value ?? false;

  @override
  List<int> get debugRemoteEmbeddedStreamIndices => <int>[
    for (final RemoteVideoEmbeddedSubtitleTrack t
        in _episode.remoteEmbeddedSubtitleTracks)
      t.streamIndex,
  ];

  @override
  bool get debugIsPlaying => _controller?.isPlaying ?? false;

  @override
  int get debugChapterCount => _controller?.chapters.length ?? 0;

  @override
  bool get debugControlsVisible => _mediaKitControlsVisible.value;

  @override
  int? get debugDurationMs => _controller?.durationMs;

  @override
  String? get debugMiningSource => _controller?.miningSource;

  @override
  String? get debugMiningAudioSource => _controller?.miningAudioSource;

  @override
  void debugHideSidePanel() => _hideVideoSidePanel();

  @override
  void debugShowChapterPanel() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    _showChapterPanel(controller);
  }

  @override
  void debugOpenDanmakuSettings() {
    _showPlayerSettings(initialCategory: 'danmaku');
  }

  @override
  void debugOpenControlsSettings() {
    _showPlayerSettings(initialCategory: 'controls');
  }

  @override
  void debugOpenDanmakuMatch() {
    _openDanmakuManualMatch();
  }

  @override
  Future<void> debugPlay() async => _controller?.play();

  @override
  Future<void> debugPause() async => _controller?.pause();

  @override
  Future<void> debugSeekMs(int positionMs) async =>
      _controller?.seekMs(positionMs);

  @override
  Future<void> debugLookupAt(
    String sentence,
    int graphemeIndex, {
    Rect? anchor,
  }) => _lookupAt(
    sentence,
    graphemeIndex,
    anchor ?? const Rect.fromLTWH(240, 200, 24, 24),
  );

  @override
  double? get debugVolume => _controller?.volume;

  VideoPlayerController? _controller;

  /// 桌面控制通道遥控面（见 `video_fushi/playback_remote.part.dart`）。
  /// Controller lookup mode adapter (hold L1 / Select; see
  /// `video_fushi/controller_lookup.part.dart`).
  _VideoControllerLookupTarget? _controllerLookupTarget;

  late final _VideoPagePlaybackRemote _playbackRemote =
      _VideoPagePlaybackRemote(this);

  /// Second-screen companion (video panel on a dual-screen handheld's bottom
  /// screen): claim, snapshots and panel commands, see companion.part.dart.
  late final VideoCompanionHook _companionHook = VideoCompanionHook(
    _VideoCompanionPageAdapter(this),
  );

  /// BUG-772：首开时新建但尚未赋给 [_controller] 的「在途」controller。持有它，才能在
  /// 用户于 `await controller.load()` 完成前退出页时，于 [dispose] 主动 dispose 取消它
  /// （触发 `loadToken++` → 在途 load 的 `_isCurrentLoad` 判据翻假、干净放弃后续原生
  /// 下发），杜绝在已离开页面上把 libmpv/WGC 完整拉起再拆的 GPU churn（进程共享 D3D
  /// device 被 device-lost 污染 → 下次启动 raster present 楔死）。换集复用不设。
  VideoPlayerController? _pendingController;

  /// TODO-1276：首开视频「转两次圈」根治开关。
  ///
  /// 根因：首开路径有**两个独立的加载指示器**接力——① 页级 [VideoLoadingOverlay]
  /// （[_buildLoadingBody]，在 `_controller`/`videoController` 为空时显示）覆盖
  /// `controller.load()`（open+seek+play）阶段；② `load()` 返回、[Video] 挂载后，
  /// media_kit 自带缓冲圈继续覆盖「已下发 play 但首帧尚未解码出画」的窗口。两个圈
  /// 背景/样式不同（页级在 surface 底、media_kit 在纯黑底），用户看到转圈消失又出现
  /// = 「转两次圈」。
  ///
  /// 修复：**首开**时把页级加载态保持到首帧真正解码出画
  /// （[VideoPlayerController.hasFirstFrame]）再挂载 [Video]——此刻 media_kit 已有帧、
  /// 不再缓冲 → 全程只有一个圈。换集（复用 controller，`_controller != null`）不改动
  /// 此值（保持 true），维持既有「换集只走 media_kit 缓冲圈」行为，且不触碰全屏路由
  /// 复用的同一 VideoController 实例（BUG-120/121）。
  bool _videoReadyToShow = false;

  /// TODO-1276：首帧就绪兜底定时器。解码异常机型（TODO-984「闪烁+空白无画面」）/ 纯
  /// 音频容器首帧永不就绪时，超时后仍切给 media_kit 由其自有状态（黑屏/缓冲圈）接管，
  /// 绝不无限转圈——只把「上界」从两个圈收敛为一个圈，保留旧行为下界。
  Timer? _firstFramePromoteTimer;

  /// BUG-2441：本次 load 期间 libmpv 报过的最后一条错误文本（[_handlePlaybackError]
  /// 记录）。**不是失败判据**，只在真判失败时附进诊断日志，帮忙定位是哪一步炸的。
  String? _lastPlaybackErrorMessage;

  /// BUG-2441：首帧兜底到点后、判定「媒体压根没打开」之前的额外宽限（毫秒）。
  ///
  /// 两段之所以分开：前段 2500ms 是「首帧还没出画」的兜底（纯音频容器、解码异常机型
  /// 都靠它切给 media_kit），本段则是「连媒体都还没打开」的宽限。取值要盖住慢盘 / 大
  /// 容器 / 冷启动的 open 耗时（本机 6.7GB、16 条流的 mkv 实测 open 一返回 duration
  /// 就有），又不能长到让用户对着黑屏干等——合计 15 秒。
  static const int _kMediaOpenGraceMs = 12500;

  /// 网络流「压根没打开」的宽限：mpv 自己的 `network-timeout` 走完再加本地文件那档
  /// 宽限。网络流不能像本地文件那样 15 秒判死（弱网首个分片握手拖过去是正常的），但
  /// mpv 的连接超时都到了、duration 与 position 仍恒 0，就只剩「打不开」一种解释
  /// （Emby 流 URL 失效 / 服务器收掉了会话 / 中继 502）。此前网络流永远不判死，
  /// 用户对着黑屏 00:00 既无提示也无重试——「有时候无法重新播放」的观感。
  static const int _kNetworkMediaOpenGraceMs =
      kMpvNetworkTimeoutSeconds * 1000 + _kMediaOpenGraceMs;

  /// [_armNetworkOpenDiagnosis] 的定时器：新一次 load / dispose 取消。
  Timer? _networkOpenDiagnoseTimer;

  /// TODO-1244：字幕对轴波形包络缓存（按段，反馈 EUvw-RjUE4）。每段 ffmpeg 逐帧能量包络
  /// 抽一次后按「音源|音轨 + 段区间」记住，之后重开波形对轴视图、滚回看过的段直接复用，
  /// 不再重跑 ffmpeg（切视频/切音轨时音源 key 变化整槽失效，见 [WaveformEnvelopeCache]）。
  final WaveformEnvelopeCache _subtitleWaveformCache = WaveformEnvelopeCache();

  /// 互联远端视频的对轴 / 重定时音轨：host 在本地裁出整集音轨，落到本机临时文件后喂给
  /// 波形 / 自动对轴 / 语音模型重定时（远端流本身 ffmpeg 抓不动，见 BUG-1004）。按
  /// `视频 id|集|音轨` 记住进行中与已完成的下载，失败的条目会被移除以便重试；退页时删文件。
  final Map<String, Future<String?>> _remoteTimingAudioFetches =
      <String, Future<String?>>{};

  /// 进度条 hover 缩略图预览调度器（TODO-669，方案 A）。仅桌面本地文件视频时创建；
  /// 移动端 / 远端流为 null（不取帧，仅经 [_onSeekBarHover] 走 timestampOnly）。
  /// 换集（视频路径变）时重建（绑新离屏取帧器），页面 dispose 时一并销毁。
  VideoThumbnailPreviewController? _thumbnailPreview;
  OffscreenVideoFrameGrabber? _thumbnailGrabber;
  VideoPlayerController? _chapterListenerController;
  VoidCallback? _chapterListener;
  bool _failed = false;

  /// 当前失败态是「媒体到点仍没打开」的判定（[_promoteVideoReadyOrDiagnose] /
  /// [_armNetworkOpenDiagnosis]）——只有这一种失败会在媒体之后真打开时自愈
  /// （[_promoteVideoReadyOnFirstFrame]）。换集取流失败等其它失败不自愈：那时控制器里
  /// 还是上一集、早就打开着，一有通知就会把新失败抹掉（BUG-4997）。
  bool _failureHealsOnOpen = false;

  /// 加载失败态的用户可读原因（[_failed] 为 true 时展示在 [_buildFailedBody]）。null
  /// = 尚无具体原因（回退到通用文案）。各失败点（book row 缺失 / 流解析失败 / 换集失败 /
  /// controller.load 抛异常）在置 [_failed] 时经 [_describeLoadFailure] 从异常派生一句
  /// 友好文案，替代旧的「只有一个红叹号、没有任何说明」。
  String? _failReason;

  /// 加载失败的原因是「视频源给的是种子（磁链）」时的那条磁链（反馈 xAeextyOV1）：
  /// 失败页据此多给一个「用种子下载」入口，把它交给下载管线。其余失败一律 null；
  /// 每个清 [_failReason] 的起点（重试 / 起播成功）同步清掉，不让旧按钮挂到新失败上。
  AnimeSourceTorrentVideoException? _failTorrentVideo;

  /// TODO-1213：当前加载阶段（网络流 / 本地共用）。非就绪态时 [_buildScaffold] 的
  /// spinner 分支据此显示带上下文的加载态（标题 + 返回 + 阶段文案）。默认 preparing，
  /// 首帧即有文案；[_loadRemoteEpisode] / [_applyLoad] 各阶段推进。就绪 / 失败 / 缺失
  /// 态走其它分支、不看它。
  _VideoLoadPhase _loadingPhase = _VideoLoadPhase.preparing;

  /// TODO-1213：字幕下载阶段的确定性进度（0..1）。仅当 host 端
  /// [RemoteVideoClient.getRemoteVideoSubtitle] 回调 onProgress 时非空 → 显进度条 +
  /// 百分比；否则 null → indeterminate spinner + 阶段文案。
  double? _subtitleProgress;

  /// TODO-897：本地视频资源缺失（被移动 / 删除 / 所在盘未挂载）。置位后
  /// [_buildScaffold] 在转圈判据之前短路成「资源缺失」态，不再无限转圈。
  bool _missingResource = false;

  /// 缺失态对应的 video book 行（用于复用 [_confirmMissingResourceDelete] 的删除
  /// 序列：删条目要 coverPath / subtitleSource / videoPath 三参数）。仅本地路径
  /// 缺失时置；远端 / 流不进缺失态故恒 null。
  VideoBookRow? _missingRow;

  /// 缺失态其实是「已归档」：用户删了原件、留下记录与封面（`archivedAt`）。不当异常
  /// 弹缺失对话框，正文换成归档说明（还能重新导入，重新导入后自动取消归档）。
  bool get _missingIsArchived => _missingRow?.archivedAt != null;

  /// 本次 _init 加载到的 video book 行（单视频 / 播放列表共用，远端为 null）。
  /// 缺失态删除序列复用其 coverPath / subtitleSource / videoPath。
  VideoBookRow? _bookRow;

  /// 作品级默认内容语言（[_initVideo] 开头读好；读失败 / 没人设过时为 null）。整库一份、
  /// 不只本集：播放中会原地换集，每集所在的作品不一定相同。
  WorkContentLanguages? _workContentLanguages;

  /// 正在播的这一集声明的内容语言：自己的 `VideoBooks.language` > 所在作品的默认语言。
  /// 本页凡是要「这个视频是什么语言」的地方都读它，不直接读 `_bookRow.language`。
  String? get _declaredContentLanguage =>
      _workContentLanguages?.declaredFor(
        _activeBookUid,
        own: _bookRow?.language,
        preferredCollectionId: widget.playlistCollectionId,
      ) ??
      _bookRow?.language;

  /// 失败非致命：读不到就当没人设过作品语言，不打断视频加载。
  Future<void> _loadWorkContentLanguages() async {
    try {
      _workContentLanguages = await WorkContentLanguages.load(
        appModel.database,
        MediaKind.video,
      );
    } catch (e, st) {
      debugPrint('[VideoFushi] 读作品内容语言失败（非致命）: $e\n$st');
    }
  }

  String? _title;

  /// 播放列表（系列）名（TODO-761，方案 B）。本地仅当本视频是播放列表（多集，
  /// [_isPlaylist] 为真）时记合集名；远端 / 在线视频记其合集归属名
  /// （[remoteVideoWorkTitle]，BUG-3332）；本地单视频保持 null。制卡时
  /// `documentTitle` 据此拼成「系列名 - 剧集名」，老 Anki 卡片模板的
  /// `{document-title}` 自动带上系列名；作品名标签与 Jimaku 检索种子也读它。
  /// 不影响播放器标题栏（仍是剧集名 [_title]）。
  String? _playlistTitle;

  /// 弹幕域独立控制器（#5572 Batch 1）：独立持有原始/过滤弹幕集、样式、屏蔽规则与
  /// 在途加载代次；显式可空懒建，避免异常早退时在 dispose 里触发未初始化的 prefs 读。
  VideoDanmakuController? _danmakuControllerField;
  VideoDanmakuController get _danmakuController =>
      _danmakuControllerField ??= VideoDanmakuController.forVideoPage(
        prefs: appModel.prefsRepo,
        playbackSettings: _playbackSettings,
      );

  /// 库内 part 文件（extension）改状态的入口：扩展不被视作 State 子类实例成员，
  /// 直接调 @protected 的 setState 会报 invalid_use_of_protected_member。由本 State
  /// 子类持有的这个转发器统一承接，零行为变化（仅转发）。
  void _rebuild(VoidCallback fn) => setState(fn);

  /// 顶栏标题的响应式来源（BUG-120）。顶栏文字渲染在 media_kit 控制条主题里，全屏是
  /// 推到根 navigator 的独立路由、进入时**快照捕获**当时的主题（含标题字符串），页面
  /// `setState` 不会重建全屏路由 → 全屏换集后标题停在旧集。改用 [ValueNotifier] + 顶栏
  /// `ValueListenableBuilder` 监听：它在全屏路由内也会随 notifier 变化自重建，标题跟上。
  final ValueNotifier<String?> _titleNotifier = ValueNotifier<String?>(null);

  /// 底栏时间显示「剩余时长」（MD3 Expressive chrome，点按底栏时间切换）。初值读
  /// 偏好 `video_time_display_remaining`；同全屏路由的标题一样走 notifier，全屏路由
  /// 快照的主题里也能跟着切。
  /// 双击快进 / 快退的涟漪提示事件（MD3 Expressive，[VideoM3eDoubleTapRipple]）。
  final ValueNotifier<VideoM3eRippleEvent?> _doubleTapRipple =
      ValueNotifier<VideoM3eRippleEvent?>(null);

  // 首次构建底栏时才读偏好（initState 读 prefs 会在未初始化的 AppModel 上抛）；
  // 显式可空字段而不是 `late final` 初始化器：dispose 只释放**已建过**的
  // notifier——没建过（错误态 / 首帧前退出）时不能在 dispose 里顺手把它建出来，
  // 那会在已失活的 element 上 `ref.read`（「Looking up a deactivated widget's
  // ancestor is unsafe」）。
  ValueNotifier<bool>? _videoTimeShowsRemainingNotifier;
  ValueNotifier<bool> get _videoTimeShowsRemaining =>
      _videoTimeShowsRemainingNotifier ??= ValueNotifier<bool>(
        _appModel.prefsRepo.videoTimeDisplayRemaining,
      );

  /// 切换底栏时间显示（已播 ⇄ 剩余）并记住。
  void _toggleVideoTimeRemaining() {
    _pokeControlsVisible();
    final bool next = !_videoTimeShowsRemaining.value;
    _videoTimeShowsRemaining.value = next;
    unawaited(_appModel.prefsRepo.setVideoTimeDisplayRemaining(next));
  }

  /// 字幕跳转列表面板的可见性（TODO-069；asbplayer 式 transcript 面板）。
  ///
  /// 用 [ValueNotifier] 而非 setState：面板渲染在 media_kit controls builder 内的
  /// [Stack]（[_buildVideoControlsInner]），全屏是推到根 navigator 的独立路由、不随
  /// 本页 setState 重建（与标题 [_titleNotifier] 同源，BUG-120）。监听 notifier 才能
  /// 让窗口与全屏两种场景都随 L 键 / 入口按钮翻转可见。
  final ValueNotifier<bool> _subtitleListVisible = ValueNotifier<bool>(false);

  /// 全屏字幕浏览器的开合（见 subtitle_browser.part.dart）。
  late final VideoSubtitleBrowserController _subtitleBrowser =
      VideoSubtitleBrowserController(
        onEnter: _onSubtitleBrowserEnter,
        onExit: _onSubtitleBrowserExit,
      );

  /// 浏览器里正在编辑的那张卡的例句范围；null = 没在制卡。
  final ValueNotifier<SubtitleBrowserMineRange?> _subtitleBrowserMine =
      ValueNotifier<SubtitleBrowserMineRange?>(null);

  /// 每次长按一个新对象：制卡卡片按它换 key（改范围不换）。
  Object _subtitleBrowserMineSession = Object();

  /// 制卡卡片里的词条预览（取卡片字段）。
  final GlobalKey<VideoSubtitleMinePreviewState> _subtitleBrowserPreview =
      GlobalKey<VideoSubtitleMinePreviewState>();

  /// BUG-1907：请求字幕列表面板展开搜索框的计数器（每 +1 一次请求）。
  /// 见 `_requestSubtitleListSearch`——整表快捷键够不到面板，只能这样递话。
  final ValueNotifier<int> _subtitleSearchRequests = ValueNotifier<int>(0);

  /// BUG-877：字幕列表面板左边缘拖拽中的临时宽度（逻辑像素）。仅拖动期间非 null，
  /// [_subtitleJumpSidePanel] 优先用它实时反映拖动；拖动结束落 Drift preferences 后复位 null，
  /// 回到读持久化值。避免每次 `onHorizontalDragUpdate` 都写 DB。
  double? _subtitleListWidthDrag;

  /// BUG-930：鼠标是否正悬在字幕列表宽度拖拽把手（[_subtitleListResizeHandle]）上。
  /// 把手要显 `resizeLeftRight`（左右箭头）光标，但侧栏 [_withSubtitleListCursorReveal]
  /// 的 `onHover` 每帧经 [_forceRevealOsCursorForPanel] **原生强设** OS 光标为 `basic`
  /// （箭头，BUG-391 缓解），会盖掉框架为把手下发的 resize 光标 → 调宽光标永远出不来。
  /// 悬在把手上时置真，让 [_forceRevealOsCursorForPanel] 让位（不再强设 basic），把光标
  /// 交给把手 MouseRegion 声明的 resize。只被 hover 回调读、不触发重建，故不走 setState。
  bool _pointerOverSubtitleResizeHandle = false;

  /// 剧集列表 push-aside 侧栏可见性（TODO-638）。剧集列表此前是
  /// `showModalBottomSheet`（底部弹层），与其它侧栏（字幕列表 push-aside、设置 /
  /// 倍速等 overlay）显示风格不一致。改成与字幕列表同款的 push-aside 侧栏后，可见性
  /// 同样用 [ValueNotifier]（全屏路由也响应，与 [_subtitleListVisible] 同源，BUG-120）。
  /// 与字幕列表互斥：同一时刻右栏只占其一，开一个先关另一个（避免两侧栏分占右栏）。
  final ValueNotifier<bool> _episodeListVisible = ValueNotifier<bool>(false);

  /// YouTube 聊天回放栏（横屏推挤式侧栏）可见性（拍板台 zTedU_pOQF）。与字幕列表 /
  /// 选集轨道 / 浮层面板互斥，用 [ValueNotifier] 的理由同 [_subtitleListVisible]。
  final ValueNotifier<bool> _liveChatVisible = ValueNotifier<bool>(false);

  /// 「高级制卡」贴右面板开着（拍板台 1svmxWOCYT-preview）：画面让到左边，见
  /// [_withAdvancedMiningDock]。[ValueNotifier] 的理由同 [_subtitleListVisible]（全屏路由也响应）。
  final ValueNotifier<bool> _advancedMiningPanelOpen = ValueNotifier<bool>(
    false,
  );

  /// 当前 YouTube 视频的聊天回放；没有聊天回放 / 不是 YouTube 流时为 null
  /// （见 live_chat.part.dart）。
  VideoLiveChatReplay? _liveChat;

  /// [_liveChat] 绑定的播放器（位置推送源）；换了播放器就重建会话。
  VideoPlayerController? _liveChatController;

  /// 聊天栏字符命中句柄（查词浮层 barrier 用，同 [_subtitleListHitTester]）。
  final VideoLiveChatHitTester _liveChatHitTester = VideoLiveChatHitTester();

  /// 聊天栏上正在查的词（消息 id + 字位区间）；只在查词浮层开着时显示。
  ({String messageId, int start, int count})? _liveChatLookupHighlight;

  /// 「聊天栏显示用户名」偏好的本页快照（偏好变了经 [_onLiveChatPrefsChanged] 重建）。
  bool _liveChatShowAuthorPref = true;

  final ValueNotifier<_VideoSidePanelState?> _videoSidePanel =
      ValueNotifier<_VideoSidePanelState?>(null);

  /// TODO-1351：下次构建设置面板时要定位到的分类（`audio` / `subtitle` / null=默认）。
  /// 「音频轨」「字幕轨」按钮把轨切换收进设置面板对应 tab，靠它把面板直接开在目标分类。
  String? _settingsInitialCategory;

  /// 下次构建「字幕」面板时是否把「副字幕」可展开区直接展开（竖屏工具栏「⋯」里的
  /// 「副字幕」入口用，拍板台 jJt0PSb1LO）。每次开面板都由 [_showPlayerSettings] 重写。
  bool _expandSecondarySubtitlesOnOpen = false;

  final ValueNotifier<_VideoControlPopoverKind?> _videoControlPopover =
      ValueNotifier<_VideoControlPopoverKind?>(null);
  final Map<String, LayerLink> _controlPopoverItemLinks = <String, LayerLink>{};
  final Map<String, GlobalKey> _controlPopoverTargetKeys =
      <String, GlobalKey>{};
  LayerLink? _activeControlPopoverLink;
  _VideoControlPopoverPlacement? _activeControlPopoverPlacement;
  VideoControlSlot? _activeControlPopoverSourceSlot;
  VideoControlItem? _activeControlPopoverSourceItem;

  /// 浮层收起判据（固定 / 悬停 / 按住三条来源，BUG-4250）：hover 关闭也认按住，
  /// 拖滑条拖出浮层边界时不收。
  late final VideoControlPopoverHoverDismiss _controlPopoverHoverDismiss =
      VideoControlPopoverHoverDismiss(onDismiss: _hideControlPopover);
  bool get _controlPopoverPinned => _controlPopoverHoverDismiss.pinned;

  /// 画面内控制布局编辑模式（TODO-440）。用 [ValueNotifier] 而非普通 setState：
  /// 叠层渲染在 media_kit controls builder 里，全屏路由同样需要即时开关。
  final ValueNotifier<bool> _videoControlEditMode = ValueNotifier<bool>(false);

  /// 当前 9 槽控制按钮布局的响应式来源（TODO-466）。
  ///
  /// 保存「画面上编辑」草稿后，窗口页 setState 能刷新普通页面树，但全屏路由和
  /// media_kit controls builder 是独立子树；只改字段/落偏好会让当前控制层继续用旧
  /// theme 快照。用 notifier 推进当前布局，并在 controls builder 内重建控制主题，
  /// 窗口与全屏都能立即反映新槽位。
  final ValueNotifier<VideoControlLayout> _controlLayoutNotifier =
      ValueNotifier<VideoControlLayout>(VideoControlLayout.currentChrome);

  /// 沉浸布局存值（JSON，空串 = 没改过、按 [_controlLayout] 派生）。与
  /// [_controlLayoutNotifier] 同理走 notifier：全屏路由那棵独立子树只在通知时重建。
  /// 存原值而不是解码结果，是因为「没改过」要跟着普通布局实时派生。
  final ValueNotifier<String> _immersiveControlLayoutJson =
      ValueNotifier<String>('');

  /// 自定义「快捷键 1..4」按钮的绑定（槽位 → 视频动作）。与 [_controlLayoutNotifier]
  /// 同样走 notifier 而不是裸字段：控制层（含全屏路由那棵独立子树）只在监听到通知时
  /// 才重建，绑定改了却不通知 = 按钮图标/行为停在旧动作上（BUG-391 那条「漏监听 =
  /// 改了白改」的同款陷阱，见 layout.part.dart 的 merge 列表）。
  final ValueNotifier<VideoCustomActionBindings> _customActionBindingsNotifier =
      ValueNotifier<VideoCustomActionBindings>(VideoCustomActionBindings.empty);

  /// 当前生效的自定义按钮绑定表。
  VideoCustomActionBindings get _customActionBindings =>
      _customActionBindingsNotifier.value;

  /// 字幕轨菜单的枚举状态（字幕源列表 + 加载中）。走 notifier 而不是 `_rebuild`
  /// 裸字段：枚举在字幕面板挂载那一刻触发（[_ensureSubtitleMenuSourcesLoaded]，
  /// 侧栏滑入动画正在进行），以前开始 / 结束各一次整页 setState，侧栏整块面板与
  /// media_kit 控件层（`Video` 拿到新参数 → `VideoViewParameters` 变）各重建两遍，
  /// 打开动画卡住大半秒（BUG-5887）。只有字幕轨区
  /// （[_buildSubtitleTrackSettingsSection]）监听它重建；与其它页面状态一起变的
  /// 写入点仍可放在 `_rebuild` 里（整页重建照样读到新值）。
  final ValueNotifier<({List<SubtitleSource> sources, bool loading})>
  _subtitleMenu = ValueNotifier<({List<SubtitleSource> sources, bool loading})>(
    (sources: const <SubtitleSource>[], loading: false),
  );

  List<SubtitleSource> get _subtitleMenuSources => _subtitleMenu.value.sources;
  set _subtitleMenuSources(List<SubtitleSource> sources) =>
      _subtitleMenu.value = (
        sources: sources,
        loading: _subtitleMenu.value.loading,
      );

  bool get _subtitleMenuLoading => _subtitleMenu.value.loading;
  set _subtitleMenuLoading(bool loading) => _subtitleMenu.value = (
    sources: _subtitleMenu.value.sources,
    loading: loading,
  );

  /// 「按内嵌字幕对齐」进行中：抽轨可能要几十秒，期间再点不重入。
  bool _referenceSyncRunning = false;

  /// BUG-1863：本页在前台期间是否真的进过后台（`paused` / `hidden`，**不含**
  /// `inactive`）。回前台时据它决定要不要重建视频解码链，见
  /// [_refreshDecodeAfterResumeIfNeeded]。
  bool _enteredRealBackground = false;

  /// 本页全部「临时按住播放」的记账（查词浮层 / 副屏查词 / 选词光标 / 进后台 /
  /// 编辑字幕对话框）。谁按着、放手后续不续播只在 [PlaybackHoldSet] 里判一次；
  /// 页面不再各记一个「是不是我停的」布尔量。
  late final _VideoPlaybackHoldTarget _playbackHoldTarget =
      _VideoPlaybackHoldTarget(this);

  /// 手改单条字幕的唯一写入口（字幕列表行菜单与字幕工作台共用一条队列）。
  late final SubtitleCueEditor _cueEditor = SubtitleCueEditor(
    database: _appModel.database,
    currentKeys: () => _subtitleTextOverrideKeys,
    onWritten: _onSubtitleCueWritten,
    onFailed: _onSubtitleCueWriteFailed,
  );

  late final PlaybackHoldSet _playbackHolds = PlaybackHoldSet(
    _playbackHoldTarget,
    stopBorrowed: _playbackHoldTarget.stopPreview,
  );

  /// 拍板台 42UUu_kcwD-media：此刻正「后台继续放声音」（进后台时开关开着、正在播，
  /// 视频轨已挂起）。期间视频挂在系统媒体会话上（锁屏 / 通知 / 耳机键 / Android 前台
  /// 服务），观看时长按有声书后台听书的口径照计（只计时长、不计字幕字数）；回前台清。
  bool _backgroundAudioActive = false;

  /// 后台放声音时的系统媒体会话（首次用到才建；没开过开关的人永远不碰 audio_service）。
  VideoBackgroundMediaSession? _backgroundMediaSession;
  VideoControllerMediaSessionTarget? _backgroundMediaTarget;
  VideoPlayerController? _backgroundMediaTargetController;

  /// 锁屏卡封面（本机文件）：按路径缓存是否存在，卡片每次推送都现取信息。
  ({String path, Uri? uri})? _backgroundMediaCover;

  /// 正在异步探测是否存在的封面路径（BUG-3756：封面常在网络盘上，不许同步 stat）。
  String? _backgroundMediaCoverProbing;

  /// BUG-939：`_subtitleMenuSources` 已成功枚举时对应的本地视频路径。字幕轨枚举
  /// （ffprobe 探测内嵌轨 + 同目录外挂）按此 key 记忆：同一视频重开「字幕」分类直接
  /// 用缓存渲染，不再每次重跑 ffprobe 显加载条、也不再把已枚举出的字幕轨先清空重来
  /// （用户报「字幕轨每次都要加载、明明没可加载的地方；之前有的字幕还会消失要等」）。
  /// null=尚未为当前视频枚举 / 已失效（换视频）→ 下次打开重新枚举。BUG-1329：导入或
  /// 下载新字幕档**不**作废这个 key（那会换来一整趟无谓的容器重探 + 长时间加载条），
  /// 新档由 `_registerImportedSubtitleSource` 记进 `_episode.importedSubtitleSources`，渲染时
  /// 与本枚举结果合并（BUG-1861，不再写进本缓存）。
  String? _subtitleMenuSourcesPath;

  /// BUG-1861：本次播放会话里**落盘并应用过**的外挂字幕档（Jimaku 下载 / 手动导入）。
  ///
  /// 与 `_subtitleMenuSources`（纯枚举结果：内封轨 + 视频同目录 sidecar）是两份独立
  /// 真相，渲染时由 `mergeImportedSubtitleSourcesForMenu` 合并。独立存放的理由见该函数
  /// 注释：枚举可能失败 / 在途 / 因换集失配，而「这个档案就在盘上、刚被应用」是不依赖
  /// 枚举的既成事实，不能被枚举缓存的有效性 gate 掉（那正是用户报的「字幕应用上了但
  /// 列表里没有」）。远端模式同样维护它——远端主 / 副字幕轨行都只覆盖 host sidecar /
  /// YouTube 轨 / host 内封轨，本机下载或导入的档案此前在远端根本没有对应行（两栏都
  /// 没有）。是本集状态：在 [VideoEpisodeState.importedSubtitleSources]。

  /// 当前视频是否有内封章节（TODO-424）：控制条章节入口按钮的显隐门控。章节列表是
  /// [VideoPlayerController.refreshChapters] open 后**异步**填充的，故缓存这个布尔并由
  /// [_onControllerChaptersChanged] 监听 controller 通知刷新——章节就绪后触发一次
  /// setState 让按钮出现（控制条主题在 build 里构造一次，不监听 controller 不会自重建）。
  bool _hasChapters = false;

  /// 锁定 / 沉浸模式（TODO-101）。开启后：鼠标移动 / 单击不再唤起 media_kit 控制条
  /// （顶/底栏按钮全部不弹），视频纯画面播放；但查词（点字幕字符）与所有键盘 / 手柄
  /// 快捷键（上下句、seek、字幕列表、播放暂停等）仍照常工作。痛点：「每次鼠标查词就
  /// 弹按钮有点烦」。
  ///
  /// 用 [ValueNotifier] 而非 setState：锁定态要在 media_kit controls builder 内的
  /// [Stack]（[_buildVideoControlsInner]）里 gate `AdaptiveVideoControls` 的指针、并驱动
  /// 常驻解锁按钮的显隐；全屏是推到根 navigator 的独立路由、不随本页 setState 重建
  /// （与 [_titleNotifier] / [_subtitleListVisible] 同源，BUG-120）。监听 notifier 才能
  /// 让窗口与全屏两种场景都随锁屏按钮 / 快捷键翻转。
  final ValueNotifier<bool> _immersiveLocked = ValueNotifier<bool>(false);

  /// 视频内角标通知（mpv 式 OSD）。取代会从屏幕底部弹出、遮挡控制条、且与 mpv 等
  /// 播放器观感割裂的 Material SnackBar（用户要求改成 mpv 那样的左上角短暂提示）。
  /// null=不显示。渲染在 [_buildVideoControls] 的 controls overlay 里，故窗口/全屏
  /// 都显示；[IgnorePointer] 包裹，绝不拦截点击（不破坏单击暂停 / 拖放 / 字幕查词）。
  final ValueNotifier<_VideoOsdMessage?> _osdNotifier =
      ValueNotifier<_VideoOsdMessage?>(null);

  /// OSD 自动消失定时器（每次 [_showOsd] 重置）。
  Timer? _osdTimer;

  /// 制卡结果队列（左上角、OSD 下方）：与底部制卡 toast 同一个
  /// [FushiMineNoticeStack]，处理中原地变成结果、连续几张叠起来。只经
  /// [_showMineOsd] 写入。
  final MineNoticeController _mineNotices = MineNoticeController();

  /// 全局发出的提示（制卡链的自动重排失败、后台制卡结果……，它们不知道视频页在前台）由本页
  /// 接管、落左上角 OSD（BUG-931）。前台判据（本页是当前最顶层路由；查词弹窗在本页自己的
  /// 嵌套 navigator 里，不算盖住）在 [MineNoticeHostState] 里。
  @override
  void showHostedMineNotice(MineNotice notice) => _showMineOsd(
    notice.message,
    notice.status,
    term: notice.term,
    reading: notice.reading,
    detail: notice.detail,
    fallbackAction: notice.action,
  );

  @override
  void dismissHostedPendingMine(String term) =>
      _mineNotices.dismissPending(term);

  @override
  void showHostedNotice(HostedNotice notice) => _showOsd(
    notice.message,
    severity: notice.severity,
    backgroundColor: notice.backgroundColor,
    textColor: notice.textColor,
  );

  /// 「识别一次当前画面」请求序号（反馈 X3ozgOAx8v）：[_ocrCurrentFrame] 每次 +1，
  /// 暂停 OCR 覆盖层看到变化就手动识别当前暂停帧（见
  /// [VideoGraphicSubtitleOcrOverlay.manualRequestSerial]）。
  final ValueNotifier<int> _manualFrameOcrRequests = ValueNotifier<int>(0);

  /// 在线视频后台制卡在途数（弹窗已返回「已加入」、媒体还在准备）。驱动右上角角标
  /// （见 mine_queue.part.dart），与 OSD 一样用 notifier，全屏路由也跟着刷新。
  final ValueNotifier<int> _minesInFlight = ValueNotifier<int>(0);

  /// 本视频「看完再制卡」列表里还没写入 Anki 的卡数（待写入 + 写入失败）。
  final ValueNotifier<int> _stagedMineCount = ValueNotifier<int>(0);

  // ── 竖屏播放（拍板台 P9AS-fvjJh；方法见 portrait.part.dart）──

  /// 本次会话的显式方向（控件栏转屏按钮按过之后）；null = 跟「记住的作品方向」/ 设置。
  VideoOrientationLock? _orientationOverride;

  /// 「记住每部作品的方向」记下的方向（视频就绪时由 [_VideoPortrait.
  /// _refreshRememberedOrientation] 从逐条播放设置表读出）。
  VideoOrientationLock? _rememberedOrientationLock;

  /// 当前视频宽高比（尺寸出来前 null）：竖版视频判据与「按视频比例」进入方向用。
  double? _videoAspectRatio;

  /// 竖屏学习版式下半屏当前页签。
  final ValueNotifier<VideoPortraitTab> _portraitTab =
      ValueNotifier<VideoPortraitTab>(VideoPortraitTab.subtitles);

  /// 竖屏工具栏副字幕轨名为补枚举字幕轨已经探测过的视频路径
  /// （[_VideoPortrait._secondarySubtitleTrackLabel]：每个视频只补跑一次）。
  String? _portraitTrackLabelsProbedFor;

  /// 「竖屏时显示字幕列表」上次看到的值：偏好仓库每次通知都比一下，真变了才重建。
  bool _portraitSubtitleListPref = true;

  /// 竖屏查词卡是否拉满到视频下沿（否则半屏）。
  bool _portraitLookupExpanded = false;

  /// 竖屏查词卡拖动条拖动中的实时高度；null = 没在拖。
  double? _portraitLookupDragHeight;

  /// 竖屏学习版式视频条下沿到屏顶的距离（版式 build 时记下；普通布局为 0）。查词卡
  /// 停靠几何在根 Overlay 的 layout 回调里读它，不在那里借本页 context 重算。
  double _portraitVideoBottom = 0;

  /// 视频画面（media_kit [Video] 连同 controls）在横屏布局与竖屏学习版式之间搬家时
  /// 保留同一个 element，转屏不重建播放器 chrome 的状态。
  final GlobalKey _videoSurfaceKey = GlobalKey(debugLabel: 'video-surface');

  /// 在途的后台制卡任务。离开页面时先等它们暂存完，再统一写入。
  final List<Future<void>> _backgroundMineJobs = <Future<void>>[];

  /// 本页所在的 [ProviderContainer]，在 [didChangeDependencies]（element 仍 active）
  /// 时抓住。**不能**在 [dispose] 里或跨 async gap 之后 `ref.read`：那时 element 已经
  /// deactivated，debug 抛「Looking up a deactivated widget's ancestor is unsafe」、
  /// release 抛「No ProviderScope found」（与 BUG-513、`opds_server_settings_section`
  /// 同一类）。退出时写入「看完再制卡」列表恰恰只在 dispose 里跑，用 `ref` 就必然
  /// 失败、一张卡都写不进去。container 本身活得比页面久，dispose 时从它读到的是当时的
  /// Anki 后端（切了「制卡发到主机」也跟得上）。
  late ProviderContainer _providerContainer;

  /// 自动连播倒计时剩余秒数（TODO-639）。null=没有倒计时；非空时画面右下角显示
  /// 「N 秒后播放下一集 · 取消」可点 overlay，归零后进下一集。与 [_osdNotifier] 分开：
  /// 这个 overlay 必须可点（取消按钮），不能套 [IgnorePointer]。
  /// 远端**换集**在途的加载阶段（null = 没在换集）。换集不经页级加载态（Scaffold 的
  /// 转圈判据里 [_videoReadyToShow] 恒 true，见其注释），此前旧集照播、进度条照走、
  /// 零反馈；互联 / 媒体服务器建流是亚秒级没人察觉，视频源扩展取流是秒到几十秒级
  /// （多跳 hoster 解析，桥超时 45 s），用户看到的就是「点了下一集没反应」。这里
  /// 只驱动一层非模态 OSD（[_buildRemoteSwitchOverlay]），不碰 [_videoReadyToShow]
  /// （那会拆 [Video] 重建、全屏路由丢实例，BUG-120）。
  final ValueNotifier<_VideoLoadPhase?> _remoteSwitchPhase =
      ValueNotifier<_VideoLoadPhase?>(null);

  /// 远端最近一次尝试起播的集下标：换集取流失败后用户点「重试」，[_initRemote] 该回到
  /// **要切的那集**，而不是作品页点开的起播集（此前重试恒回起播集，表现为「换不了集、
  /// 一重试又回第 1 集」）。
  int? _remoteLastAttemptedEpisode;

  final ValueNotifier<int?> _autoAdvanceCountdownNotifier = ValueNotifier<int?>(
    null,
  );

  /// 自动连播倒计时定时器（每秒 -1，归零触发进下一集）。
  Timer? _autoAdvanceCountdownTimer;

  /// 倒计时进入的目标集索引（[_cancelAutoAdvanceCountdown] / 归零推进时用）。
  int? _autoAdvanceCountdownTarget;

  /// Page-level level HUD value (0..100). Null means hidden.
  final ValueNotifier<_VideoLevelHudState?> _levelHudNotifier =
      ValueNotifier<_VideoLevelHudState?>(null);

  /// TODO-1119 / BUG-545：Windows「高显卡占用黑屏闪烁」运行时提示条可见性。控制器判定
  /// 疑似黑闪时经 [_handleSuspectedBlackFlicker] 置 true；用 [ValueNotifier] 而非 setState
  /// （提示条挂在 media_kit controls builder 的 Stack，全屏路由也需即时开关，与其它 OSD
  /// 同源，BUG-120）。方法域在 flicker_notice.part.dart。
  final ValueNotifier<bool> _blackFlickerNoticeNotifier = ValueNotifier<bool>(
    false,
  );

  /// 本会话是否已弹过一次黑闪提示（每会话最多一次；与偏好「不再提示」共同门控）。
  bool _blackFlickerNoticeShown = false;

  /// 流式原盘会话的「反复缓冲 → 建议下载到本机」提示（remote_disc_buffering.part.dart）。
  final ValueNotifier<bool> _remoteDiscBufferingNoticeNotifier =
      ValueNotifier<bool>(false);
  final RemoteDiscBufferingMonitor _remoteDiscBufferingMonitor =
      RemoteDiscBufferingMonitor();

  /// Auto-hide timer for the page-level level HUD.
  Timer? _levelHudTimer;

  /// media_kit 底部控制条 **真实** 可见性（TODO-364）——单一真相源，由 media_kit 自己的
  /// 控制条 State 在每次 `visible` 变化时推进来。
  ///
  /// 历史根因（TODO-129 旧实现）：media_kit 把控制条可见性 `visible` 与隐藏 `Timer` 藏在
  /// 私有 State，旧 Fushi 侧另建一份 **镜像** [_videoControlsVisible] + 一个独立隐藏
  /// `Timer`（已删）复刻同一套触发源喂给字幕避让。两套 `Timer` 各自计时、
  /// 各入口（hover / 移动 tap / 键盘 poke）独立维护 → 镜像与真实控制条 **相位会反**：
  /// 进度条起落动画中又来一次操作时，镜像翻成与真实可见态相反，字幕避让方向就反了
  /// （用户：「进度条起来下去同时其他操作字幕行为相反，让他们用同一个变量」）。
  ///
  /// 修复：vendored media_kit_video fork 给两套控制主题加 `visibilityNotifier`，控制条
  /// State 每次改 `visible` 都推进本 notifier（见 third_party/media_kit_video/PATCHES.md）。
  /// 本字段即那唯一真相源，字幕避让消费它派生出的 [_videoControlsVisible]，彻底消除独立
  /// 镜像 + 第二个 `Timer` 的相位漂移。窗口 / 全屏复用同一 controls builder，故两套主题
  /// 都注入同一个 notifier。
  final ValueNotifier<bool> _mediaKitControlsVisible = ValueNotifier<bool>(
    false,
  );

  /// 字幕避让真正消费的控制条可见性（TODO-129/364）。**单一写入点** =
  /// [_applyControlsVisibilityFromMediaKit]：它把 media_kit 真实可见性
  /// （[_mediaKitControlsVisible]）按沉浸锁 / 侧栏 / 字幕列表门控取下限派生进来。不再有
  /// 任何入口直接乐观翻它（那是 TODO-364 相位反的根因），故它恒等于「真实可见态 且 无遮挡
  /// overlay」。
  ///
  /// 用 [ValueNotifier] 而非 setState：字幕 overlay 在 media_kit controls builder 内的
  /// [Stack]（[_buildVideoControlsInner]），全屏是推到根 navigator 的独立路由、不随本页
  /// setState 重建（与 [_titleNotifier] / [_immersiveLocked] 同源，BUG-120）。监听
  /// notifier 才能让窗口与全屏两种场景字幕都随控制条显隐上顶 / 落回。
  final ValueNotifier<bool> _videoControlsVisible = ValueNotifier<bool>(false);

  /// 「跳转回退」历史（位置 = 播放器轴毫秒），见 jump_history.part.dart。
  final JumpHistory<int> _videoJumpHistory = createVideoJumpHistory();

  /// 历史所属的集（`bookUid#集号`），换集懒清空；见 [_VideoJumpBack._syncVideoJumpScope]。
  String? _videoJumpScope;

  /// 正在执行「返回 / 前进」：期间的 seek 不再入栈。
  bool _videoJumpRestoring = false;

  /// media_kit 进度条拖动的出发点记账（进度条 seek 绕过 controller）。
  final VideoSeekBarJumpTracker _seekBarJumpTracker = VideoSeekBarJumpTracker();

  /// 历史变化计数：顶栏按钮 / 「⋯」菜单行 / 进度条刻度在全屏路由里也要跟着重建，
  /// 走 notifier 而非 setState。
  final ValueNotifier<int> _videoJumpHistoryRevision = ValueNotifier<int>(0);

  /// 「跳转记录」三项设置（顶栏图标 / 刻度 / 自动隐藏）：只在这三项变化时通知，
  /// 并进顶栏按钮与刻度的重建源，设置一改立刻生效（全屏路由同样跟随）。
  ///
  /// 首次用到才建（读 `appModel.prefsRepo`，initState 时 AppModel 可能还没初始化，
  /// 见 initState 注释）。[dispose] 只释放建过的那份：用 `late final` 时，没走到
  /// 顶栏就退出的页面（如书不存在的错误态）会在 dispose 里**首次**求值、经
  /// `ref.read` 在已停用的 element 上找祖先而抛错。
  JumpHistoryPrefsListenable get _videoJumpPrefs => _videoJumpPrefsOrNull ??=
      JumpHistoryPrefsListenable.fromRepository(appModel.prefsRepo);
  JumpHistoryPrefsListenable? _videoJumpPrefsOrNull;

  /// 顶栏「跳转记录」图标的自动隐藏计时（时长取 [_videoJumpPrefs]，默认 0 = 不
  /// 隐藏；只藏图标，记录 / 面板 / 刻度保留，下次跳转再出现）。同样首次用到才建。
  JumpHistoryAutoHide get _videoJumpAutoHide =>
      _videoJumpAutoHideOrNull ??= JumpHistoryAutoHide(prefs: _videoJumpPrefs);
  JumpHistoryAutoHide? _videoJumpAutoHideOrNull;

  /// 鼠标当前是否悬停在右 / 左浮动学习按钮 rail 上（BUG-283）。
  ///
  /// 根因：rail 按钮是 opaque 的 [IconButton]，叠在 media_kit 桌面控制条那个**全画面**
  /// hover-tracking [MouseRegion] 之上。鼠标移到 rail 按钮上时，Flutter MouseTracker 把
  /// 最顶命中切到按钮 → media_kit 的 `MouseRegion.onExit` 触发 → 它**立即**把 `visible`
  /// 置 false（见 media_kit `material_desktop.dart` 的 `onExit`）→ [_videoControlsVisible]
  /// 派生为 false → rail [SizedBox.shrink] 消失 → 鼠标位置下方重新变成 media_kit region →
  /// `onEnter` 把 visible 拉回 true → rail 重现 → 鼠标又落按钮上 → 每帧级别快速闪烁。
  ///
  /// 修复（消除特殊情况，而非去抖/延迟掩盖）：rail 的显隐判据改为
  /// `[_videoControlsVisible] || 鼠标正悬在 rail 上`。鼠标进 rail 即置本标记 true，rail 在
  /// hover 期间永不被 media_kit 的瞬时 visible 抖动收走 → 振荡根除。进 rail 同时
  /// [_pokeControlsVisible] 喂合成 hover 给 media_kit（其自身设计的续命路径），底层控制条
  /// 也跟着保持，观感统一。仅桌面有 hover 语义（移动端无，[ValueNotifier] 恒 false 不影响）。
  final ValueNotifier<bool> _railHovered = ValueNotifier<bool>(false);

  /// 视频左侧常驻锁 / 解锁按钮（TODO-126）的可见性。非沉浸态显示锁图标（进入沉浸）、
  /// 沉浸态显示解锁图标（退出沉浸）。沉浸锁定态整层侧栏（沉浸布局）跟它一起显隐。
  ///
  /// 与 [_videoControlsVisible] 同样走「hover / tap 唤起 + 2s 自动淡出」时序，但**独立于
  /// 它**：沉浸态下 [_markControlsVisible] 被锁强制 false（防 media_kit 控制条弹出），若解
  /// 锁按钮复用 [_videoControlsVisible] 就会被一起 gate 成永久淡出、再也唤不回（用户就没有
  /// 可见退出口了）。故另起一份不被锁 gate 的可见性源 [_pokeLockButton]，保证沉浸态解锁按钮
  /// 无操作淡出后仍能被鼠标移动 / 触屏唤回。Esc / Shift+L 始终可解锁（守卫已钉），淡出不
  /// 影响这两条退出口。用 [ValueNotifier] 让全屏路由也随之翻转（与 [_immersiveLocked] /
  /// [_videoControlsVisible] 同源，BUG-120）。初始 true：开页先显示让用户发现锁按钮，2s 淡出。
  final ValueNotifier<bool> _lockButtonVisible = ValueNotifier<bool>(true);

  /// 鼠标是否正悬在侧边锁 / 解锁（沉浸）按钮上（TODO-388，BUG-294）。
  ///
  /// 根因：侧边锁按钮的可见性走 [_lockButtonVisible] + [_pokeLockButton] 的 2s 自动淡出
  /// 定时器，唤起只发生在「鼠标在视频区移动」时（[_videoControlsHoverWrap] 的 onHover →
  /// [_pokeLockButton]）。一旦鼠标**静止悬停在按钮本身**上，不再有 hover 事件续命定时器，
  /// 2s 后按钮就在光标正下方淡出消失——与用户报告「沉浸按钮鼠标放上去会消失」一致。
  /// 屏幕右侧 rail 按钮用 [_railHovered] + [_railHoverKeepAlive] 解决同类问题（hover 期间
  /// 顶住显示、永不被自动淡出收走）。本字段把同一机制套到锁按钮上：鼠标进按钮置 true 顶住
  /// 可见、移出置 false 让可见性回落到 [_lockButtonVisible] 的自然淡出。仅桌面有 hover。
  final ValueNotifier<bool> _lockButtonHovered = ValueNotifier<bool>(false);

  /// 侧边锁 / 解锁按钮自动淡出定时器（TODO-126）。每次 [_pokeLockButton] 唤起重置。
  Timer? _lockButtonHideTimer;

  /// OS 鼠标光标是否应隐藏的单一真相源（TODO-318 / BUG-258）。
  ///
  /// 根因：media_kit 自己用 `MouseRegion(cursor: none)`（`hideMouseOnControlsRemoval`）在
  /// 控制条淡出时隐藏光标，但 fushi 把 overlay chrome（锁按钮 rail / OSD / 字幕跳转面板等）
  /// 叠在 media_kit 之上 → 最上层 MouseRegion 的 cursor 解析胜出 → 鼠标放到这些 chrome 上时
  /// 光标重现；沉浸锁态下 [IgnorePointer] 又剥了 media_kit 的 region，光标更无人隐藏。
  ///
  /// 解法：在 controls 子树最外层（[_videoControlsHoverWrap]）包一个 `MouseRegion(cursor:
  /// none)`，由本 notifier 驱动统一胜出，盖过所有 chrome。隐藏时机镜像 controls 自动隐藏
  /// 2s 计时 + 沉浸锁态；真实鼠标移动经 [_handleVideoControlsHover] 自然唤回（置 false）。
  /// 用 [ValueNotifier] 让全屏路由也响应（与 [_videoControlsVisible] / [_immersiveLocked]
  /// 同源，BUG-120）。仅桌面有 OS 光标语义；移动端 [_videoControlsHoverWrap] 透传 child。
  final ValueNotifier<bool> _cursorHidden = ValueNotifier<bool>(false);

  /// 翻转 OS 光标隐藏单一真相源（TODO-318）。仅桌面生效（移动端无 OS 光标）。
  void _setCursorHidden(bool hidden) {
    if (!_isDesktopVideoControls) return;
    _cursorHidden.value = hidden;
  }

  /// 系统栏（状态/导航/手势栏）**当前是否真正可见**（TODO-658/BUG-383）。视频页进入即
  /// [SystemUiMode.immersiveSticky] 隐藏系统栏，故默认 `false`。由 [SystemChrome.
  /// setSystemUIChangeCallback] 在系统栏可见性变化时回写（仅移动端注册）。
  ///
  /// 这是 [_videoBottomSystemInset] 是否计入底部系统 inset 的**唯一权威开关**：
  /// `MediaQuery.viewPadding.bottom` / `padding.bottom` 在 targetSdk 35 强制 edge-to-edge
  /// + **手势导航**下，即便 immersiveSticky 已隐藏导航栏，仍上报手势条物理高度（引擎
  /// `getInsets(systemBars())` 在手势导航下照单全收，见 Flutter #170640，且 padding 与
  /// viewPadding 在无键盘时同源 = 换字段不解决问题）→ 旧实现把这段恒非零的 inset 永久
  /// 叠进进度条/字幕/刻度带几何，进度条被顶高到屏幕中上部（BUG-370 当初只重申
  /// immersiveSticky 是治标，inset 仍非零）。改读系统栏**真实可见性**：隐栏（沉浸态，
  /// 常态）→ inset=0，进度条回到惯例 `基线+按钮条+间距`；导航栏真显示（三键导航 / 手势条
  /// 临时唤出）→ 计入 inset 避开它（保 BUG-184「导航栏可见时进度条上移避让」本意）。
  bool _systemBarsVisible = false;

  /// 注册系统栏可见性回调（仅移动端）。immersiveSticky 隐栏 → `false`；上划临时唤回 /
  /// 三键导航显示 → `true`。回写 [_systemBarsVisible] 并 `setState` 重建进度条/字幕/刻度
  /// 几何（[_mobileControlsTheme] / [_subtitleControlsBottomReserve] / 章节刻度带均在
  /// build 期读 [_videoBottomSystemInset]）。桌面无系统栏语义，不注册。
  void _registerSystemBarsVisibilityCallback() {
    if (!isMobilePlatform) return;
    SystemChrome.setSystemUIChangeCallback((
      bool systemOverlaysAreVisible,
    ) async {
      if (!mounted) return;
      if (_systemBarsVisible == systemOverlaysAreVisible) return;
      setState(() => _systemBarsVisible = systemOverlaysAreVisible);
    });
  }

  /// media_kit [Video] 的键盘焦点节点。media_kit 的 `Video` 自带 FocusNode + 内置
  /// 快捷键（空格=播放/暂停、方向键=快进/快退/音量等）。本页把这个节点提到 State 持有，
  /// 是为了在任何**会夺走窗口键盘焦点的覆盖层**（对话框 / bottom sheet / 系统文件选择器）
  /// 关闭后，能主动把焦点还给 [Video]——否则那些覆盖层关闭后焦点悬空，空格等快捷键失灵
  /// （根因：FilePicker 打开系统对话框抢走焦点，关闭后不会自动归还）。见 [_focusOwnership]。
  final FocusNode _videoFocusNode = FocusNode(debugLabel: 'videoKeyboard');

  /// media_kit controls 子树内的 [BuildContext]（在 [_buildVideoControls] 用 [Builder]
  /// 捕获）。覆盖默认键盘快捷键时，全屏相关 helper（[isFullscreen]/[toggleFullscreen]/
  /// [exitFullscreen]）必须用 controls 子树内的 context 才能找到 media_kit 的
  /// `FullscreenInheritedWidget` / `VideoStateInheritedWidget`——本页 build 的 context 是
  /// 它们的祖先，传进去会查不到。故捕获一个后代 context 供 Escape/F 快捷键用。
  BuildContext? _videoControlsContext;
  final Stopwatch _videoInputClock = Stopwatch()..start();
  final VideoGamepadSecondaryTapDeduper _videoGamepadSecondaryTapDeduper =
      VideoGamepadSecondaryTapDeduper();
  DateTime? _lastVideoPointerUpAt;
  Offset? _lastVideoPointerUpPosition;

  /// 当前按住的**非主键**指针（右键 / 中键 / 侧键）的 `PointerEvent.pointer` 集合。
  ///
  /// 存在的唯一理由：[PointerUpEvent.buttons] 在抬起那一刻恒为 0——按钮号只在按下
  /// 事件里有，[_handleVideoPointerUp] 自己拿不到「这次抬起的是哪个键」。所以按钮判据
  /// 必须在按下侧记账（[_recordVideoPointerButton]），抬起侧查表
  /// （见 BUG-2403：双击判定不看按钮号，右键双击画面 = 切全屏）。
  ///
  /// 判据恒用 [domMouseButtonFromPointerButtons]——全仓同一个按钮折叠函数（设置页
  /// 录制、鼠标绑定通道、右键菜单读的都是它）。左键与触摸在那里恒折不出按钮号，故
  /// 恒不入集合，双击全屏 / 双击 seek / 移动端双击暂停行为逐字不变。
  final Set<int> _nonPrimaryVideoPointers = <int>{};

  /// 按下时落在控件上（控制条 / 浮层按钮）的指针集合，判据见 [videoPointerHitsChrome]。
  /// 与 [_nonPrimaryVideoPointers] 同一套按下记账、抬起取走：落点是按下那一刻的渲染树
  /// 说了算（与手势竞技场同一时刻），抬起前控件淡出或挪位都不改变这次点击的归属。
  final Set<int> _chromeVideoPointers = <int>{};

  /// 归字幕查词的触摸指针（设成双击触发时落在字上的每一击、已触发查词的长按），由
  /// 字幕层在按下 / 触发时登记。宿主的双击判定走旁路 Listener、不进手势竞技场，不登记
  /// 就会在查词的同时再快进 / 暂停一次。
  final Set<int> _subtitleLookupPointers = <int>{};

  /// 按在字上、但单击不查词的触摸指针（长按 / 双击触发）：它若是单击，稍后由
  /// [_forwardSubtitleTapToControls] 按「单击画面」处理，抬起时不先处理一遍。
  final Set<int> _subtitleTapPointers = <int>{};

  final _VideoSurfaceTapSignal _videoSurfaceTapSignal =
      _VideoSurfaceTapSignal();

  /// 画面字幕（文本层、图形字幕 OCR 层、浮层 barrier 上换词）共用的触摸手势归属。
  late final SubtitleTouchLookup _subtitleTouchLookup = SubtitleTouchLookup(
    trigger: () => _asbConfig.subtitleLookupTrigger,
    onTap: _forwardSubtitleTapToControls,
    onTapPointer: _subtitleTapPointers.add,
    onLookupPointer: _subtitleLookupPointers.add,
  );

  /// 浮层 barrier 上同一触发方式；不接管单击——那一下照旧是点击关窗。
  late final SubtitleTouchLookup _barrierTouchLookup = SubtitleTouchLookup(
    trigger: () => _asbConfig.subtitleLookupTrigger,
  );

  /// 最近一次按在查词浮层 barrier 上的指针类型（[_onDismissBarrierTap] 只拿得到坐标）。
  PointerDeviceKind _barrierPointerKind = PointerDeviceKind.touch;

  /// media_kit 控制条此刻收不收画面上的指针（沉浸锁 / 侧栏 / 编辑态拦截）。
  bool get _videoControlsIgnorePointers =>
      _immersiveLocked.value ||
      _videoSidePanel.value != null ||
      _videoControlEditMode.value;

  void _forwardSubtitleTapToControls() {
    if (_discLearningBlocked ||
        _episodeListVisible.value ||
        _videoSidePanel.value != null) {
      return;
    }
    _toggleImmersiveSubtitleReveal();
    if (_videoControlsIgnorePointers) return;
    _videoSurfaceTapSignal.poke();
  }

  bool _videoFullscreenTransitioning = false;

  /// 全屏路由当前是否在栈上：进全屏置位、全屏路由 future 完成（任意退出路径：
  /// Esc / F / 按钮 / 双击 / 系统返回）复位。
  ///
  /// 这是窗口侧 controls 在全屏期间必须卸载（[VideoControlsFocusGate]）的唯一依据：
  /// 全屏路由会用**同一个** [_videoFocusNode] 再挂一个 [Focus]，若窗口侧 controls
  /// 不卸载，退全屏时全屏侧 Focus dispose 的 detach 会把节点从焦点树摘除，窗口侧
  /// 只剩 stale attachment、永远不再 reparent → 节点永久孤儿、此后所有
  /// [_focusOwnership] 的回收（含每个菜单/对话框关闭后的归还）全部静默失效——这正是
  /// 「设置/导入/点外部后快捷键失灵」在打过逐点 refocus 补丁后仍复发的共同根因
  /// （TODO-040/042）。
  bool _videoFullscreenActive = false;

  /// 当前在栈上的全屏路由（[_videoFullscreenActive] 为真时非 null）。
  /// [_canOwnVideoFocus] 用它判定全屏期间「键盘所有者路由」是否被
  /// 对话框/遮罩压住（`isCurrent`），避免切窗返回时抢走全屏内对话框的焦点。
  PageRoute<void>? _videoFullscreenRoute;

  /// BUG-839：`initialFullscreen` 新页「首帧就绪后重进全屏」的一次性闸门。
  /// controls 首建帧（设 [_videoControlsContext]）可能晚于就绪帧，所以就绪只是「开闸」，
  /// 真正的尝试由 context 赋值点（[_captureVideoControlsContext]）与失败 / 缺失态渲染
  /// 事件驱动，不再逐帧轮询（video-36e，见 [_scheduleInitialFullscreenIfNeeded]）。
  late final VideoInitialFullscreenGate _initialFullscreen =
      VideoInitialFullscreenGate(
        schedulePostFrame: (void Function() callback) => WidgetsBinding.instance
            .addPostFrameCallback((Duration _) => callback()),
        attempt: _attemptInitialFullscreen,
      );

  /// BUG-2043：本页是否持有从上一集页**接管**来的原生全屏（窗口已是原生全屏、栈上
  /// 尚无本页的全屏路由）。initState 经 [_claimHandedOverNativeFullscreen] 置真；就绪
  /// 后压上全屏路由（退出改由路由 pop 收口）、再换下一集（所有权继续传递）或
  /// [_releaseHandedOverNativeFullscreen] 亲自退出，三者都把它翻假。
  bool _ownsHandedOverNativeFullscreen = false;

  /// 观看统计采集器（字幕字数 + 完成标记 + 喂空闲门；时长由它的墙钟时钟计）；首次
  /// load 建，dispose 释放。
  VideoWatchTracker? _watchTracker;

  /// 学习计时门（与漫画 / PDF 共用判据 [studyClockGateMayRun]，2026-11-07 所有者拍板
  /// 「视频也像小说一样暂停计时」）：真后台 / 最小化停（`paused` / `hidden`）；失焦
  /// （`inactive`）时仍在播放照常计、停着就停；被根导航上未豁免的路由盖住（对话框 /
  /// 菜单 / 整页；全屏路由豁免）停；页内侧板 / 剧集列表压着画面停
  /// （[videoStudyClockLocallyCovered]）；手动暂停停。只在 tracker 采样期间起表
  /// （[VideoWatchTracker.isSampling]）——采样停了就没人喂空闲门。
  ///
  /// 起表时从设置刷空闲门（改了「空闲多久停止计时」不必重开视频）；焦点在本 app 的
  /// 桌面查词窗里不算失焦（暂停查词也算时间）；每次落定向跨面仲裁
  /// [VideoStudyAccrualArbiter] 报到（与浏览器扩展视频同时播放时只一边入账时长）。
  late final StudyClockRunGate _studyClockGate = StudyClockRunGate.forClock(
    _activeWatchClock,
    idleTimeout: () => appModel.prefsRepo.readingIdleTimeout,
    focusHeldByOwnWindow: () =>
        GlobalLookupController.instance.desktopLookupInFlight,
    onApplied: (bool running, bool appForeground) =>
        _studyAccrualClaim.update(running: running, foreground: appForeground),
  );

  /// 采样中的观看时钟（采样停了 = null，门不起表）。
  StudyClock? _activeWatchClock() {
    final VideoWatchTracker? tracker = _watchTracker;
    if (tracker == null || !tracker.isSampling) return null;
    return tracker.clock;
  }

  /// 本页在视频跨面入账仲裁里的登记；时钟的 `isActive` 读它的 [timeAllowed]。
  late final VideoStudyAccrualClaim _studyAccrualClaim =
      VideoStudyAccrualArbiter.instance.claim(
        surface: VideoStudySurface.inApp,
        settle: () => _watchTracker?.clock.flushNow(),
      );

  /// 手动暂停旗的 UI 读口（控制条计时键图标随它重建）；状态持有者是
  /// [_studyClockGate]（开始方式的自动起表也会翻它）。
  ValueListenable<bool> get _studyClockManualPaused =>
      _studyClockGate.manualPauseListenable;

  /// 页内遮挡层变化 → 计时门（[videoStudyClockLocallyCovered]）。剧集列表不在这里：
  /// 它和字幕列表一样把画面挤开、不盖视频（所有者 2026-11-07 拍板不停表）。
  void _syncStudyClockLocalCover() {
    final _VideoSidePanelKind? panel = _videoSidePanel.value?.kind;
    _studyClockGate.setLocallyCovered(
      videoStudyClockLocallyCovered(
        sidePanelOpen: panel != null,
        statisticsPanelOpen: panel == _VideoSidePanelKind.statistics,
        controlEditMode: _videoControlEditMode.value,
      ),
    );
  }

  String? _discBookUid;
  String? _discBindingPath;

  /// 原盘菜单当前标题是被扫描切成集的播放列表时，各集的库行与区间（见
  /// [_discMenuEpisodeProgress]）；其余标题为 null。
  BlurayMenuTitleBinding? _discMenuEpisodes;
  int? _discNativeGeneration;
  bool _discMenuWasActive = false;

  /// 原盘菜单顶栏（返回 / 主菜单 / 弹出菜单）的显隐。原盘菜单把常规控制条整个换掉，
  /// media_kit 的自动隐藏够不着它，所以由 [_pokeDiscMenuChrome] 按与控制条同一节奏
  /// （[_videoControlsHoverDuration]）自己淡出；指针悬停或焦点落在顶栏上时顶住。
  final ValueNotifier<bool> _discMenuChromeVisible = ValueNotifier<bool>(true);
  Timer? _discMenuChromeHideTimer;
  bool _discMenuChromeHovered = false;
  bool _discMenuChromeFocused = false;

  /// 原盘会话的「按住 Esc / 手柄 B 约 1 秒直接退出」：短按交给 [_discSessionBack]，
  /// 按满直接 [_exitDiscSession]，按住期间画圆环进度。
  late final DiscExitHold _discExitHold = DiscExitHold(
    onExit: () => unawaited(_exitDiscSession()),
  );

  /// 正片阶段「返回」回盘菜单那一级的执行者：只有盘拒绝菜单调用才落到退出会话，
  /// 回菜单请求在途时连按的返回直接吞掉（[_discSessionReturnToMenuOnBack]）。
  final DiscMenuReturn _discMenuReturn = DiscMenuReturn(
    isRefusal: isVideoDiscMenuCallRefusal,
  );

  /// 原盘画面上同时按下的指针数：两指点击 = 呼出 / 收起控制栏（BD-J 盘拿不到按钮
  /// 几何，单指点击全交给盘）。
  int _discSurfacePointers = 0;
  bool _discMultiTouch = false;

  /// 用户已要求退出原盘会话（按满 / Cmd+W / 「退出原盘」）：之后的返回链不再走
  /// 「先呼出控制栏」那一步。页面随即 pop，不需要复位。
  bool _discSessionExitRequested = false;

  List<SubtitleTrack>? _discLastSubtitleTracks;
  int _discSubtitleTracksRevision = 0;
  String get _activeBookUid =>
      _discBookUid ?? _driver.episodeBookUid ?? widget.bookUid;
  bool get _discLearningBlocked =>
      _controller?.isBlurayNavigationSession == true &&
      (_controller!.discMenuActive || !_controller!.discTitleReady);
  SourceReviewSession? _sourceReviewSession;

  /// 程序（CLI / AI 助手）打开的页：真正播起来之前不记观看（[VideoUnattendedOpenGate]）。
  late final VideoUnattendedOpenGate _unattendedOpen = VideoUnattendedOpenGate(
    unattended: widget.unattended,
  );

  /// 位置走到 [posMs] 的这一拍该不该拦下；就在这一拍转正时把观看采集器补建起来。
  bool _unattendedOpenBlocks(int posMs) {
    final VideoPlayerController? controller = _controller;
    if (_unattendedOpen.observe(posMs) && mounted && controller != null) {
      _ensureWatchTracker(controller, _title ?? '');
    }
    return _unattendedOpen.pending;
  }

  bool _reviewContinued = false;
  bool _sourceReviewPlayPending = false;
  bool _disposedDuringSourceReview = false;
  bool get _sourceReviewActive =>
      _disposedDuringSourceReview ||
      (_sourceReviewSession?.isReview ??
          widget.sourceReviewSession?.isReview ??
          (widget.sourceReview != null && !_reviewContinued));

  /// BUG-3490：卡片片段回看中对音轨 / 主副字幕 / 主副调轴的切换只在本次生效。保存动作
  /// 按种类暂存（同种只留最后一次，key 与值在切换当时就已捕获），点「从这里继续观看」
  /// 时按正常逻辑补存（本地偏好 + 同步 host）；回看中退出则整批丢弃。
  late final SourceReviewDeferredWrites<_ReviewChoiceKind>
  _reviewDeferredChoiceWrites = SourceReviewDeferredWrites<_ReviewChoiceKind>(
    isReview: () => _sourceReviewActive,
  );

  /// 保存一次用户的播放选择：回看中暂存，否则立即写。
  Future<void> _saveReviewableChoice(
    _ReviewChoiceKind kind,
    Future<void> Function() write,
  ) => _reviewDeferredChoiceWrites.save(kind, write);

  /// 「从这里继续观看」：把回看中暂存的选择按正常逻辑补存。
  Future<void> _flushReviewDeferredChoiceWrites() =>
      _reviewDeferredChoiceWrites.flush(
        onError: (Object e) => debugPrint(
          '[VideoFushiPage] deferred review choice save failed: $e',
        ),
      );

  /// 回看期间压住一切远端进度 / 会话上报（BUG-3490）：回看直接串流，「不影响服务器
  /// 进度」由这道闸门保证，不再要求先下载。
  late final SourceReviewRemoteReportGate _remoteReportGate =
      SourceReviewRemoteReportGate(isReview: () => _sourceReviewActive);

  /// 互联远端视频播放会话：每一集载入时的开播三方判定（BUG-4436，与 sweep 同一份）
  /// + 实时上报（BUG-4432：同一条目最多一个在途 + 一个待发，慢网下每秒的上报不排
  /// 长队）。首次用到时按当前互联客户端建，客户端换了就换一个（[_remoteSessionFor]）。
  ///
  /// `dispose` 不关它：退出路径的最后一次落库（[exitAfterPersist] 发起、pop 后才
  /// 走到上报）可能晚于 `dispose`，关掉就丢了退出瞬间的断点接力（BUG-3367）。它不持
  /// 有任何资源，在途 / 待发发完即闲置。
  InterconnectRemotePlaybackSession? _remoteSession;

  InterconnectRemotePlaybackSession _remoteSessionFor(
    InterconnectSyncBackend client,
  ) {
    final InterconnectRemotePlaybackSession? current = _remoteSession;
    if (current != null && identical(current.backend, client)) return current;
    current?.close();
    return _remoteSession = InterconnectRemotePlaybackSession(
      db: appModel.database,
      backend: client,
    );
  }

  @override
  void recordLookup() {
    if (_sourceReviewActive) return;
    super.recordLookup();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool portraitBars =
        isAndroidPlatform &&
        MediaQuery.orientationOf(context) == Orientation.portrait;
    if (_portraitBars != portraitBars) {
      _portraitBars = portraitBars;
      _systemBarsVisible = portraitBars && !_immersiveLocked.value;
      unawaited(_applyVideoImmersiveMode());
    }
    _ownerRoute = ModalRoute.of(context);
    _providerContainer = ProviderScope.containerOf(context, listen: false);
    _playbackRouteMark.attach(ModalRoute.of(context));
    _companionHook.attach(ModalRoute.of(context));
    _studyClockGate.attach(ModalRoute.of(context));
    final SourceReviewSession? session =
        widget.sourceReviewSession ?? SourceReviewScope.maybeOf(context);
    if (identical(session, _sourceReviewSession)) return;
    _sourceReviewSession = session;
    // A manually opened next episode can inherit an already-continued session.
    // Its later draft/busy notifications are not another request to play.
    _reviewContinued = session != null && !session.isReview;
    // 换了会话：同一槽位再登记先摘旧的；退场 / 成了孤儿时摘当下那个（BUG-5604）。
    if (session != null) {
      session.addListener(_onSourceReviewChanged);
      onTeardown(
        () => session.removeListener(_onSourceReviewChanged),
        slot: #sourceReviewSession,
      );
    } else {
      onTeardown(() {}, slot: #sourceReviewSession);
    }
    _registerExternalNavigation();
  }

  void _onSourceReviewChanged() {
    if (!mounted || _sourceReviewActive || _reviewContinued) return;
    _reviewContinued = true;
    _sourceReviewPlayPending = true;
    unawaited(_flushReviewDeferredChoiceWrites());
    _playAfterSourceReviewIfReady();
    setState(() {});
  }

  /// BUG-2502: continuing a paused source review is an explicit play action.
  /// Keep it pending while load() is in flight: that load may already have
  /// captured autoPlay=false, and notification alone cannot change it.
  void _playAfterSourceReviewIfReady() {
    final VideoPlayerController? controller = _controller;
    if (!mounted ||
        _sourceReviewActive ||
        !_sourceReviewPlayPending ||
        controller == null) {
      return;
    }
    _sourceReviewPlayPending = false;
    _ensureWatchTracker(controller, _title ?? '');
    // BUG-3490：远端回看的起播上报被闸门压住了；「从这里继续观看」才是这次正常观看的
    // 起点，在此补发起播（之后的暂停 / 心跳 / 停止才有会话可挂）。
    final RemotePlaybackInstance? playback =
        _episodeSlot.current.remotePlayback;
    if (playback != null) {
      _startRemotePlaybackSession(
        playback,
        controller.persistablePositionMs ?? controller.positionMs ?? 0,
      );
    }
    unawaited(controller.play());
    unawaited(controller.flushPosition());
    _focusOwnership.reclaimAfterFrame(FocusReclaimCause.chromeToggled);
  }

  /// 进程退出 flush 回调引用（TODO-086/BUG-191）：initState 登记到
  /// [ExitFlushRegistry]，dispose 注销。保证未落库的播放位置 + 观看统计在
  /// exit(0) 前写穿。
  ExitFlushCallback? _exitFlushCallback;

  /// 查词浮层栈（与阅读器/词典页同款，由共享 [DictionaryPopupController] 管理）。
  /// 在 initState 安全读取一次 lowMemory 构造——不可放字段初始化器懒读 appModel，
  /// 否则首次访问可能落在 dispose/deactivate 的 postframe（element 树不稳定）→ ref.read 抛错。
  late final DictionaryPopupController _popup;

  /// 诊断用 Flutter 帧耗时探针（2026-09-22）。与 libmpv 每秒属性采样同节奏、同一把
  /// uptime 尺，好把「GPU/解码掉帧」和「UI 线程被字幕层重建占住」两类卡顿分开。随
  /// 页面生命周期起停；诊断关闭时 [VideoFrameTimingProbe.start] 直接返回。
  final VideoFrameTimingProbe _frameProbe = VideoFrameTimingProbe(
    label: 'video-page',
  );

  /// 字幕字符命中句柄：查词浮层的 dismiss barrier 用它反查「点到的是不是另一个字幕
  /// 字符」，是则切换查词、保持暂停（见 [_onDismissBarrierTap] / [VideoSubtitleHitTester]）。
  final VideoSubtitleHitTester _subtitleHitTester = VideoSubtitleHitTester();

  /// 沉浸锁定态点画面显示 / 遮回当前主字幕的句柄（[_maybeToggleImmersiveSubtitleReveal]）。
  final VideoSubtitleRevealHandle _subtitleRevealHandle =
      VideoSubtitleRevealHandle();

  /// 字幕**列表侧栏**字符命中句柄（BUG-874）：与 [_subtitleHitTester] 对称。查词浮层的
  /// dismiss barrier 盖在推挤式字幕列表侧栏之上、抢走点击，故 barrier 在底部字幕 miss 后再
  /// 用本句柄反查「点到的是不是列表里某行某个字符」，是则切换查词、保持浮层（见
  /// [_onDismissBarrierTap] / [VideoSubtitleListHitTester]）。
  final VideoSubtitleListHitTester _subtitleListHitTester =
      VideoSubtitleListHitTester();

  /// 全屏字幕浏览器那份列表的命中句柄：它开着时侧栏列表仍挂在下面，两处各绑各的。
  final VideoSubtitleListHitTester _subtitleBrowserHitTester =
      VideoSubtitleListHitTester();

  /// 画面字幕上 [globalPos] 处的字；全屏字幕浏览器盖着画面时没有。
  SubtitleCharHit? _pictureSubtitleHitAt(
    Offset globalPos, {
    bool exactOnly = false,
  }) => _subtitleBrowser.isShown
      ? null
      : _subtitleHitTester.hitTest(globalPos, exactOnly: exactOnly);

  /// BUG-880：最后一次已知的全局指针位置。桌面查词只在鼠标**移动**派发的 `PointerHoverEvent`
  /// 上触发（画面字幕 overlay 的 `_handleShiftHover`、字幕列表行的 hover、barrier 的
  /// [_onDismissBarrierHover] 都如此），故光标停在词上不动、按 Shift 却因「没有 hover 移动
  /// 事件」而查不出来——用户报的「按了不出」核心根因。页面根 [Listener.onPointerHover] 与
  /// [_onDismissBarrierHover] 持续把最新位置写进这里，Shift 按下瞬间即在此位置反查立即查词。
  Offset _lastGlobalPointerPos = Offset.zero;

  /// BUG-880：Shift 键按下瞬间用 [_lastGlobalPointerPos] 反查字幕字符并立即查词（不必抖鼠标）。
  /// 先查画面字幕命中句柄（[_subtitleHitTester]，含嵌套门控 [shouldSwitchWordOnBarrierTap]），
  /// 未命中再查字幕列表侧栏（[_subtitleListHitTester]）。命中即走与移动触发的 hover 换词同一
  /// 去重入口 / 列表查词入口，故与连续 hover 查词天然去重、不会同词双查。[Offset.zero]（尚无
  /// hover：移动端或刚进页面）不触发。
  void _triggerShiftLookupAtLastPointer() {
    if (_lastGlobalPointerPos == Offset.zero) return;
    final SubtitleCharHit? hit = _pictureSubtitleHitAt(_lastGlobalPointerPos);
    if (hit != null) {
      if (VideoFushiPage.shouldSwitchWordOnBarrierTap(
        topVisibleIndex: _topVisiblePopupIndex,
        hitSubtitle: true,
      )) {
        _handleSubtitleHoverLookup(
          hit.sentence,
          hit.graphemeIndex,
          hit.charRect,
          hit.cue,
        );
      }
      return;
    }
    // 字幕列表 / 聊天回放栏（推挤式侧栏，[_sideListHitAt]）。
    final _SideListHit? listHit = _sideListHitAt(_lastGlobalPointerPos);
    if (listHit != null) {
      // 与上面画面字幕那条（走 [_handleSubtitleHoverLookup]）同一性质：按 Shift 在指针
      // 所在处查词就是悬停查词，只是省掉了「抖一下鼠标」，故同样算悬停会话。
      listHit.lookup(fromHover: true);
    }
  }

  /// 承载查词浮层栈的根 Overlay 入口；非空时浮层栈渲染在根 Overlay（窗口/全屏统一，
  /// 全屏时浮在 media_kit 全屏路由之上）。栈空时移除、栈变化时 `markNeedsBuild`。
  OverlayEntry? _popupOverlayEntry;

  /// 最近一次查词所在字幕句（整条 cue 文本）；[onMineEntry] 制卡时作 sentence。
  /// 点字符查词时即时记录，确保制卡例句是「点词那一刻的那句字幕」。
  String _lastLookupSentence = '';

  /// 最近一次字幕查词所在 cue。制卡可能发生在弹窗打开后数秒，此时视频播放位置可能已
  /// 变化；GIF / sasayaki 音频必须仍然导出点词那句，而不是制卡瞬间的 currentCue。
  AudioCue? _lastLookupCue;

  /// [_lastLookupSentence] 是从字幕还是聊天里点的，与上面两个字段同一刻写：聊天查词时
  /// [_lastLookupCue] 只是音画锚点，不是句子（BUG-6490，取句见 [resolveVideoMiningText]）。
  VideoLookupTextOrigin _lastLookupOrigin = VideoLookupTextOrigin.subtitle;

  /// 拍板台 lmJyeqpCaO：最近一次「无字幕时间」画面 OCR 查词猜出的句子音频锚点（它的
  /// cue 就是当时的 [_lastLookupCue]），见 `untimed_audio.part.dart`。
  _UntimedAudioAnchor? _untimedAudioAnchor;

  /// 最近一次字幕查词那一刻的播放位置（播放器轴毫秒）。「高级制卡」的「查词时画面」
  /// 指的就是这一刻（[_lookupAt] 写入）。对话框试听后放回哪里不看它，看试听前的实际位置
  /// （[VideoPlayerController.previewRangeMs]）。
  int? _lastLookupPositionMs;

  /// 正开着的「高级制卡」对话框会话（锁住的查词画面、在线流缓冲副本、缩略图缓存）。
  /// [buildAdvancedMiningSections] 建，对话框 onClosed 释放；制卡在同步前缀里读它。
  _VideoAdvancedMiningSession? _advancedMiningSession;

  /// BUG-3492：后台写入还没落地时排队的覆盖请求（每个词只留最后一次），落地后执行。
  final PendingMineOverwrites<_QueuedVideoOverwrite> _pendingOverwrites =
      PendingMineOverwrites<_QueuedVideoOverwrite>();

  /// 最近一次字幕查词命中的词在字幕上的范围（BUG-2091），由 [_lookupAt] 按引擎回报的
  /// 匹配长度写入；查无结果写 null。**不**在关栈路径复位——overlay 拿到的是
  /// [_activeSubtitleLookupHighlight] 这个派生值：弹窗栈全关即 null，任何关闭路径都
  /// 自动正确，不存在只在成功路径复位的布尔镜像。
  SubtitleLookupHighlight? _subtitleLookupHighlight;

  /// 传给 [VideoSubtitleOverlay] 的高亮：仅弹窗栈还有可见层时才亮。
  SubtitleLookupHighlight? get _activeSubtitleLookupHighlight =>
      _hasVisiblePopup ? _subtitleLookupHighlight : null;

  /// TODO-270 E「查词窗口多句合一制卡」(乙方案·视频车道)：会话级制卡草稿缓冲。弹窗点
  /// 「+句」把当前正查字幕句（[_lastLookupSentence]）+ 其 cue 的画面/音频时间窗推进
  /// 这里，连续查多句累积；制卡（[onMineEntry] / [onUpdateEntry]）时把草稿全部句 +
  /// 当前句用 [MiningSentenceDraft.composeText] 合成 sentence 字段、用
  /// [MiningSentenceDraft.composeAudioRange] 合并成「首句起→末句止」的单一区间（GIF +
  /// 音频共用）。制卡
  /// 成功或关闭整条查词浮层栈后清空。视频所有 cue 同属一个视频文件，故区间合并恒成功
  /// （[MiningSentenceDraft] 把 [AudioPlaybackRange.audioFileIndex] 当文件键，视频统一
  /// 用 0）。reader/有声书车道（[ReaderFushiPage] 的 `_miningDraft`）共用同一草稿模型。
  final MiningSentenceDraft _miningDraft = MiningSentenceDraft();

  /// TODO-393「上 N 句 / 下 N 句」上下文选择（视频车道）：弹窗选「上 N 句 / 下 N 句」
  /// 把当前正查字幕句之前/之后的 N 条 cue 作上下文整体设置进本视频会话级制卡草稿，
  /// 返回上下文句总数（上 N + 下 N）。mixin 的 [buildNestedPopupLayer] 据此非空回调让
  /// popup 渲染上下文选择器。
  @override
  Future<int> Function(int prevCount, int nextCount)?
  get onSetSentenceContextToDraft => _setSentenceContextToDraft;

  /// 「选择句子上下文」对话框里手改某一句文本（视频车道）：只把草稿里那一句的**文本**
  /// 换掉，cue 的时间窗（音频/画面身份）原样保留——用户改的是会写进卡片的那行字
  /// （字幕错字、去掉说话人名），不是这句对应视频里的哪一段。
  @override
  Future<void> Function(SentenceContextSlot slot, int index, String text)?
  get onEditSentenceContextText => _editSentenceContextText;

  /// 「选择句子上下文」对话框里移除 / 恢复某一句前文/后文（视频车道）。
  @override
  Future<void> Function(SentenceContextSlot slot, int index, bool removed)?
  get onRemoveSentenceContext => _removeSentenceContext;

  /// 「选择句子上下文」对话框的试听（视频车道）：本机播放器从合并区间首句播到末句
  /// 句尾自动停（[_previewSentenceContextAudio]）。
  @override
  Future<bool> Function()? get onPreviewSentenceAudioToDraft =>
      _previewSentenceContextAudio;

  @override
  Future<void> Function()? get onStopSentenceAudioPreviewToDraft =>
      () async => _controller?.stopPlayRange();

  /// 「高级制卡」对话框的句子 / 音频 / 图片分区（视频车道）。实现见
  /// [_VideoAdvancedMining]；在任何 await 之前锁住查词画面。
  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) => _driver.advancedMiningSections();

  /// TODO-382「+句」可撤销（视频车道）：弹窗点「清空已加句子」清掉本会话累积的全部草稿
  /// 句，回传清空后的句数（恒 0）。不动字幕列表「选入词卡」的 cue 选择集（两套独立机制）。
  @override
  Future<int> Function()? get onClearSentenceDraftToDraft =>
      _clearSentenceDraft;

  @override
  ValueListenable<SentenceContextCounts> get sentenceContextCounts =>
      _miningDraft.contextCounts;

  @override
  ValueListenable<bool> get sentenceContextLocked => _miningDraft.locked;

  /// Niratan「制卡前调整·选择句子上下文」（视频车道）：把当前草稿真实上下文句 + 当前
  /// 正查字幕句（[_lastLookupSentence]）打包给弹窗预览。视频无「词在句中的字符偏移」
  /// 缓存（cue 文本非阅读器 DOM 选区），词偏移传 null——弹窗侧回退到首次出现高亮。
  @override
  Future<Map<String, Object?>> Function()?
  get onSentenceContextPreviewToDraft =>
      () async => buildSentenceContextPreview(
        draft: _miningDraft,
        current: _lastLookupSentence,
        currentOffset: null,
      );

  /// 本次查词会话是否由**悬停**发起（字幕盒 `onCharHover` / 浮层 barrier 的 hover 换词，
  /// 两条都汇聚到 [_handleSubtitleHoverLookup]）。只有它为真，指针离开字幕与浮层后才
  /// 自动关栈续播（[VideoFushiPage.shouldAutoResumeOnHoverLeave]）——点击查词是显式的
  /// 「停在这儿看」，鼠标随手移开不该把它关掉。
  ///
  /// 写入点只有两处：悬停入口置 true、点击入口（[_handleSubtitleLookupTap] 默认参数）
  /// 置 false；关栈汇聚点（[_popNestedPopupAt] 栈空臂）复位。会话中途点了字幕换词即
  /// 降级成点击会话，之后不再自动关。
  bool _lookupOpenedByHover = false;

  /// 指针当前是否停在某层查词浮层上（[_buildNestedPopupLayer] 外包的 [MouseRegion]）。
  /// 浮层盖在 barrier 之上，指针进浮层后 barrier 收不到 hover，仅靠 barrier 一侧无法
  /// 区分「移到浮层上」与「停住不动」，故由浮层自己回报。
  bool _pointerOverLookupPopup = false;

  /// 悬停离开的意图确认表（[VideoFushiPage.hoverLeaveResumeGrace]）。
  Timer? _hoverLeaveResumeTimer;

  /// 悬停离开判定的移动节流锚（[VideoFushiPage.hoverLeaveThresholdPx]）。
  Offset _hoverLeaveLastPos = Offset.zero;

  /// 字级选词光标状态机（videoEnterCaret）：复用阅读器抽出的
  /// [DictionaryCaretController]（TODO-387 预留的跨页面复用点）。主面 =
  /// [CaretSurface.video]（字幕 overlay 登记表下标 [_subtitleCaretEntry]），键盘光标
  /// 查词后 / 手柄查词模式「进入结果」后 transfer 进顶层弹窗（[CaretSurface.popup]），
  /// 与阅读器共用弹窗 caret 全套。
  /// 域方法见 video_fushi/subtitle_caret.part.dart。
  late final DictionaryCaretController _videoCaret = DictionaryCaretController(
    this,
  );

  /// 选词光标当前停的字幕字符登记表下标（传给 [VideoSubtitleOverlay.caretEntryIndex]
  /// 画光标环）；null = 主面无锚（未激活，或字幕 gap 期环隐藏）。
  int? _subtitleCaretEntry;

  /// 光标会话的「暂停 → 再播放」迁移追踪；null = 无进行中的光标会话。见
  /// [SubtitleCaretPauseTracker]（初值必须来自进入时的播放态，否则本就暂停的视频
  /// 进光标后自动退出永久失效）。
  SubtitleCaretPauseTracker? _caretPauseTracker;

  /// 正在进入中的光标会话（会话已开、锚点等下一帧）；null = 没有。
  Future<bool>? _subtitleCaretEntering;

  /// 光标会话内当前活动 cue 集合签名（跳句/seek 后重锚判据）。
  String _caretCueSignature = '';

  // ── DictionaryCaretHost（选词光标状态机的宿主 seam）─────────────────

  @override
  bool get caretHostMounted => mounted;

  @override
  DictionaryPopupWebViewState? get caretTopPopupState {
    final int idx = _topVisiblePopupIndex;
    if (idx < 0 || idx >= _popup.entries.length) return null;
    return _popup.entries[idx].webViewKey.webViewState;
  }

  @override
  int get caretTopVisiblePopupIndex => _topVisiblePopupIndex;

  @override
  void caretSetState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  @override
  void caretExitPrimaryRing() {
    // video 主面的光标环（字幕字符高亮）在 transfer 进弹窗时**保留**——标记正在查
    // 的词（对齐 lyrics 面语义）。控制器只对 CaretSurface.reader 调本方法，此处
    // 防御性 no-op。
  }

  /// 弹窗层渲染完成（DictionaryPageMixin 钩子）：光标激活时把它 transfer 进刚显示
  /// 的顶层弹窗（与阅读器 onDictionaryPopupRendered → controller 同链路）。
  ///
  /// 手柄查词模式驱动的光标例外（2026-11-22 手柄查词统一）：光标还在字幕上时查词
  /// 后**留在正文**，下一次十字键继续换词；要进弹窗按「进入结果」
  /// （[_VideoControllerLookupTarget.enterResult]）。已在弹窗上（进入结果之后）的
  /// 光标照旧跟随新渲染的嵌套层。
  @override
  void onNestedPopupRendered(int index) {
    if (_controllerLookupHoldsCaret) return;
    _videoCaret.onDictionaryPopupRendered(index);
  }

  /// 当前查词所在字幕句是否已被收藏（驱动查词浮层顶部收藏星标的实心/空心）。每次
  /// [_lookupAt] 成功后据 [_lastLookupSentence] 从镜像 [_favoritedVideoSentences] 同步
  /// 算出（video-25：不再每查一个词就把全部收藏句 JSON 读出解析），镜像重填后补刷。
  /// 视频句子收藏走与书内同一 [FavoriteSentenceRepository]（preferences JSON），来源标
  /// [kFavoriteSentenceSourceVideo]。
  bool _currentVideoSentenceIsFavorited = false;

  /// 本视频已收藏句锚点的缓存集合（驱动字幕跳转列表行内收藏星标的实心/空心，TODO-152
  /// 子A）。同步查询需要（[VideoSubtitleJumpPanel.isCueFavorited] 每次重建调用），故缓存
  /// 而非每行异步查 DB。打开列表面板时 [_refreshFavoritedCueCache] 从 repo 拉一次，
  /// 行内收藏 toggle 后增量更新。新条目按 `bookUid + cue.startMs` 匹配；旧条目没有
  /// startMs 时保留 text-only 兼容键。
  final Set<String> _favoritedVideoSentences = <String>{};

  /// 本页对收藏的增删次数（video-25）：镜像全量重填（[_refreshFavoritedCueCache]）读库
  /// 期间若本页又增删过，读到的那份快照可能早于这次写，填完要重读一次。
  int _favoriteMirrorRevision = 0;

  /// 收藏库变更订阅（[FavoriteSentenceRepository.watchChanges]）：镜像第一次填充时挂上，
  /// 之后任何来源（收藏夹页、同步合并、备份恢复、本页）改了收藏都重填一次镜像，星标不再
  /// 停在旧状态。退页取消。
  StreamSubscription<void>? _favoriteChangesSub;
  VideoRemotePlaybackBinding? _videoRemoteBinding;
  final VideoRemoteCueCache _videoRemoteCueCache = VideoRemoteCueCache();

  /// 手机遥控「在线搜索字幕」的执行体（候选按 id 记在里面，随本页释放）。
  late final RemoteOnlineSubtitleSearch _remoteOnlineSubtitles =
      RemoteOnlineSubtitleSearch(
        registry: appModel.downloadCenter.subtitleSearchRegistry,
        preferredLanguageFor: AppSubtitleWorkbenchHost(
          appModel,
        ).preferredLanguageFor,
        saveDirectory: AppPaths.videoSubtitlesDirectory,
        aligner: appModel.alignDownloadedSubtitle,
      );
  bool _initialRemoteFavoriteApplied = false;

  // ── DictionaryPageMixin 必需的抽象成员 ──────────────────────────────
  @override
  AppModel get mixinAppModel => appModel;

  @override
  ThemeData get mixinTheme => Theme.of(context);

  // 视频页的收藏/制卡计入视频统计（而非书籍统计）。
  @override
  String get dictionarySourceType => kStatSourceVideo;

  @override
  ModuleId? get lookupHostModule => ModuleId.video;

  /// TODO-1204：查词 / 制卡计数归属本视频——[title] 用 [_title]（剧集标题，与
  /// 视频统计 tile 的身份分组键对齐），[bookKey] 存
  /// [VideoFushiPage.bookUid]。远端视频无观看统计 tile，其计数仍进「查词」汇总。
  @override
  ({String? bookKey, String? title})? get lookupBookIdentity =>
      _studyStatsIdentity;

  @override
  int? get lookupTextShownMs => _controller?.shownMsOf(_lastLookupCue);

  /// 收藏词的上下文：查词所在字幕句 + 与视频收藏句同口径的锚点（集下标、cue 起点
  /// 毫秒 / 时长毫秒），收藏夹据此显示原句、跳到那一秒、截该句音频。
  @override
  FavoriteLookupContext? get favoriteLookupContext {
    final String sentence = _lastLookupSentence.trim();
    if (sentence.isEmpty) return null;
    final AudioCue? cue = _lastLookupCue;
    return FavoriteLookupContext(
      sentence: sentence,
      sectionIndex: _favoriteSectionIndex,
      // 收藏词的 bookKey 是当前这一集（[lookupBookIdentity]）：锚点换到这一集的时间轴。
      normCharOffset: cue == null ? null : _activeEpisodeAxisMs(cue.startMs),
      normCharLength: cue == null
          ? null
          : (cue.endMs - cue.startMs).clamp(0, 1 << 31).toInt(),
      subtitleTracks: _favoriteSubtitleTracksFor(cue),
    );
  }

  /// 多集播放列表的兄弟集（单视频/独立打开时为空）。统一合集 Phase 3：本地从 playlist
  /// 合集成员建、远端从 host episodes 建；只作面板/上下集/连播上下文，播放本身每集是独立
  /// 单视频（本地 pushReplacement 换集，_activeBookUid 恒为当前集）。
  List<_PlaylistEpisodeRef> _episodes = const <_PlaylistEpisodeRef>[];

  /// [_episodes] 的每一集都是一本独立的流媒体书（合集里的流媒体书 / 从 YouTube 播放列表
  /// 打开，拍板台 zGXhhMAglH）：换集 = 换到那一本的播放页（与本地合集同一条换页路径，
  /// 见 [_VideoEpisode._switchEpisode]），不是在本页向同一个远端换流。本页只播它自己那本书，
  /// [_currentEpisode] 只是它在列表里的位置，远端键不随它变（[RemoteVideoPlaybackBackend.episodeIdentity]）。
  bool _streamBookEpisodes = false;

  /// 本页放的是直播频道（[_VideoLiveChannel]）。
  bool _liveChannel = false;

  /// 频道列表的分组名（分栏键 → 名字）。
  Map<String, String> _channelGroupLabels = const <String, String>{};

  /// 本次打开已经播出来过（「最近看过」已记）。
  bool _livePlayRecorded = false;

  /// 断流重连后已播出的拍数；null = 没有待观察的重连。
  int? _liveReconnectTicks;

  /// 正在播的这一集在**它所属的书 / 流**里的集下标：单视频 / 本地合集 / 远端合集 / host
  /// 播放列表就是 [_currentEpisode]；每集一本书的列表里恒 0——那里 [_currentEpisode]
  /// 只是选集列表里的位置，列表晚到（长播放列表的后几批）、刷新重排、站内点出列表收起
  /// 都会动它，播的却还是同一集。
  int get _playingEpisodeIndex => _streamBookEpisodes ? 0 : _currentEpisode;

  /// 「还是不是同一集」的判据（书 + 集下标）：制卡排队 / 重试、跳转记录据此判换没换集。
  /// 网页档站内原地换集只换书（[_activeBookUid]）不换播放器，光比集下标看不出来。
  String get _playingEpisodeScope => '$_activeBookUid#$_playingEpisodeIndex';

  /// 流媒体书合集的合集名（制卡「系列名 - 剧集名」，见 [_initRemote]）。
  String? _streamBookSeriesTitle;

  /// 本页跟着的 YouTube 播放列表（条目按页增量到达，[_onYoutubePlaylistChanged]）。
  YoutubePlaylistEpisodes? _youtubePlaylist;

  /// 换页 / 换宿主档时交给下一页的播放列表（网页档里站内点进的列表优先于入参）。
  String? get _streamBookYoutubePlaylistId =>
      _youtubePlaylist?.playlistId ?? widget.youtubePlaylistId;

  /// 播放中合集的附加图组（v68）：剧集面板封面回退链的合集段（本集无封面 →
  /// titleCard → backdrop）。仅本地合集连播路径填充；单视频/远端恒空。
  List<MediaImageRow> _playlistCollectionImages = const <MediaImageRow>[];

  /// 本集作为本地合集的一集打开时，同合集兄弟集里最近一次的字幕选择（BUG-5464，
  /// [pickLatestSiblingSubtitleChoice]）。本集行自己没有字幕选择时 [_loadSingle] 按描述
  /// 沿用它；单视频 / 远端恒 null。
  SiblingSubtitleChoice? _siblingSubtitleChoice;

  /// [debugLastLoadSubtitle] 的存储：[_applyLoad] 入口记下本次交给播放器的字幕判定。
  ({String? source, int cueCount})? _debugLastLoadSubtitle;

  /// [debugOsdMessages] 的存储（只在 debug / 测试构建里记）。
  final List<String> _debugOsdMessages = <String>[];

  /// [debugStreamLoads] 的存储（只在 debug / 测试构建里记）。
  final List<({String? mediaUri, String? audioUrl, int positionMs})>
  _debugStreamLoads =
      <({String? mediaUri, String? audioUrl, int positionMs})>[];

  /// 播放中合集各本地集 → 绑到它的分集与各集刮削剧照（[videoFileEpisodeStillsByBook]，
  /// 与合集选集页同一份聚合）。选集面板取图链「手动封面 > 分集剧照 > 自动截图」的
  /// 剧照一环（拍板 design-player-episode-rail-stills）。成员列表建好后后台读
  /// （[_loadPlaylistEpisodeThumbSources]），不挡首帧；整体替换、从不原地改。
  Map<String, List<VideoFileEpisodeStills>> _playlistFileEpisodes =
      const <String, List<VideoFileEpisodeStills>>{};

  /// 播放中合集各本地集的封面来源（`cover_meta.json`）：判定集封面是不是用户手动
  /// 设置的。null = 还没读到（封面与剧照都有的集先停在待定占位，见
  /// `videoEpisodeThumbCandidates`）。整体替换、从不原地改。
  Map<String, CoverMeta>? _playlistCoverMeta;

  /// 选集面板剧照本地文件的「在不在」异步记忆表（零同步 IO，BUG-3756 口径）：
  /// 探测落定后作废面板 memo 并重建。
  late final AsyncFileExistenceCache _playlistStillExists =
      AsyncFileExistenceCache(
        onChanged: () {
          if (!mounted) return;
          setState(() => _episodePanelEntriesMemo = null);
        },
      );

  /// [_episodePanelEntries] 的 memo 及其三个输入的身份快照。
  ///
  /// 剧集面板常驻挂在 [_videoWithSubtitlePanel] 的 Stack 里（隐藏态留树做
  /// slide + fade），页面每次 setState 都会重建它；此前 entries 每次重建都对全部
  /// N 集重新 new [VideoEpisodeEntry] + 远端封面 provider + 跑
  /// [parsedEpisodeNumberOf] 正则，远端合集几十集时每帧白做几十次正则与 provider
  /// 构造，新 provider 实例还让每张卡的 `Image` 逐帧走 key 比较。三个输入
  /// （[_episodes] / 封面拉取器 / [_playlistCollectionImages] / [_playlistFileEpisodes] /
  /// [_playlistCoverMeta]）都是**整体替换、
  /// 从不原地改**的列表 / 对象，按身份缓存即与重算逐字等价；当前集 / 高亮由面板
  /// 按 [_currentEpisode] 单独跟随，不在 entries 里。
  List<VideoEpisodeEntry>? _episodePanelEntriesMemo;
  List<_PlaylistEpisodeRef>? _episodePanelEntriesEpisodes;
  RemoteCoverFetcher? _episodePanelEntriesFetcher;
  List<MediaImageRow>? _episodePanelEntriesImages;
  Map<String, List<VideoFileEpisodeStills>>? _episodePanelEntriesStills;
  Map<String, CoverMeta>? _episodePanelEntriesCoverMeta;

  /// 当前集索引（[_episodes] 下标）；单视频恒 0。
  int _currentEpisode = 0;

  bool _autoAdvanceInFlight = false;

  /// 流断了之后正在问线路故障转移器（[_recoverInterruptedStream]）：期间再来的
  /// EOF 不重复问。
  bool _streamRouteFailoverInFlight = false;

  /// 上一次断流续播（[_recoverInterruptedStream]）续的是哪一集、从哪续的：同一集
  /// 从那之后没往前播出 [kInterruptedStreamReconnectMinProgressMs] 就又断，就不再续播。
  ({EpisodeProgressKey key, int positionMs})? _interruptedStreamReconnect;

  /// 本地换集（pushReplacement / 接管全屏路由）在飞标志，见 [_switchEpisode]。
  bool _localEpisodeSwitchInFlight = false;
  String? _lastPrewarmedEpisodePath;

  /// 随机连播目标的记忆（拍板台 QHbRRctQdW）：同一份集清单、同一当前集只挑一次，
  /// 下一集预热与 EOF 连播拿到的是同一集。集清单整体替换 / 当前集变了即失效。
  ({List<_PlaylistEpisodeRef> episodes, int current, int? target})?
  _shuffleTargetMemo;

  /// 音量控件显示真相源（0..100，静音时为 0）（TODO-377 / TODO-438）。
  ///
  /// 底栏音量控件在 TODO-438 后只保留固定尺寸图标锚点（[_buildVolumeButton]），hover /
  /// click / tap 打开锚定按钮上方的紧凑浮层。底栏本身不内联滑条、不随 hover 改宽，仍保持
  /// 零布局位移。
  ///
  /// [VideoPlayerController.setVolume] 不发 [ChangeNotifier] 通知，控制条也不监听
  /// controller 的音量变化重建，故用本 notifier 作显示真相源：所有改音量入口（滑条拖动 /
  /// 滚轮 / 键盘音量键 / 静音切换 / media_kit 移动端竖滑）统一经 [_syncVolumeDisplay]
  /// 写它，[ValueListenableBuilder] 只重建音量图标 / 浮层子树，不重建整条。
  final ValueNotifier<double> _volumeDisplay = ValueNotifier<double>(100);

  /// 当前 video book 的可听音量记忆（0..100）。播放列表按整张 video book 共享；
  /// 每集仍只独立保存播放进度。
  double _playbackVolume = 100.0;
  double? _pendingVolumePersist;
  Timer? _volumePersistDebounce;
  double? _pendingSpeedPersist;
  Timer? _speedPersistDebounce;

  /// 当前一程起播（[VideoEpisodeSession]）：每个起播入口（[_init]、远端换集
  /// [_openRemoteEpisode]、网页换集、重新关联文件）开一程新的，同一集重载
  /// （[_reloadRemoteEpisode]）续一程；旧一程的慢路径跑完后问自己还是不是当前一程
  /// （`isCurrent`），不是就放弃应用。本集的可变状态挂在会话上，新一集即全新状态，
  /// 不逐字段复位。换集时旧一程按它自己的身份收尾（释放流 → 落断点 → 上报停止），
  /// 收尾 future 登记进 [_remoteTeardown]、不等它。
  late final VideoEpisodeSlot _episodeSlot = VideoEpisodeSlot(
    teardown: _PageRemotePlaybackTeardown(this),
    onClosing: (Future<void> closing) => persistInBackground(
      persist: () => _remoteTeardown.track(() => closing),
      onPersistError: (Object error, StackTrace stack) => ErrorLogService
          .instance
          .log('VideoFushiPage.closeEpisode', error, stack),
    ),
  );

  /// 当前一程的本集状态。**只给同步路径用**（build / 菜单 / 同步回调）：异步路径在
  /// 入口捕获那一程，await 之后经 `session.state` 读写（`fushi_episode_session_threading`
  /// 会红）。
  VideoEpisodeState get _episode => _episodeSlot.current.state;

  /// 当前一程播的是哪一集（同步路径用，同 [_episode]）。
  EpisodeIdentity get _episodeIdentity => _episodeSlot.current.identity;

  /// 此刻这一集的断点 / 字幕偏好键（同步路径用）。远端 = 当前一程的身份
  /// （[RemoteVideoPlaybackBackend.episodeIdentity] 定的那一份）；书架书（本地 / 网页档，每集一页或站内换书）
  /// = 本书 + 正在播的集下标。
  EpisodeProgressKey get _currentProgressKey =>
      _progressKeyOf(_episodeSlot.current);

  /// [session] 这一程的断点 / 字幕偏好键：同 [_currentProgressKey]，但钉在这一程上，
  /// 异步路径 await 之后写偏好用它，不会写到期间换上来的那一集名下。
  EpisodeProgressKey _progressKeyOf(VideoEpisodeSession session) =>
      _backend.progressKeyOf(
        session.identity,
        bookKey: EpisodeProgressKey(_activeBookUid, _playingEpisodeIndex),
      );

  /// 此刻这一集向 host 按集请求时的集序号（同步路径用；远端当前一程的身份）。
  HostEpisodeIndex get _currentHostEpisodeIndex =>
      _hostEpisodeIndexOf(_episodeSlot.current);

  /// [session] 这一程向 host 按集请求时的集序号（异步路径用）。
  HostEpisodeIndex _hostEpisodeIndexOf(VideoEpisodeSession session) =>
      session.identity.hostEpisodeIndex ?? HostEpisodeIndex.single;

  /// 本页对内封文本字幕整轨抽取的取消信号，按视频路径分（BUG-4838）：当前集与预热中的
  /// 下一集各一份。换了视频源时撤掉除新当前集以外的全部，退页时全撤；撤掉只是本页不再
  /// 等，共享抽取在没有别的等待方时才被强杀（`_ensureAllEmbeddedSubtitlesExtracted`）。
  final Map<String, Completer<void>> _embeddedSubtitleExtractCancels =
      <String, Completer<void>>{};

  /// 当前播放的视频文件绝对路径（枚举字幕源用）；未 load 时为 null。
  String? _currentVideoPath;

  /// 作品图谱 L2：本集识别出的 OP / ED（见 `video_fushi/theme_song.part.dart`）。
  late final VideoThemeSongTracker _themeSongTracker = VideoThemeSongTracker(
    autoSkip: () => appModel.prefsRepo.videoThemeSongAutoSkip,
    onAutoSkip: (int targetMs) => unawaited(_controller?.seekMs(targetMs)),
  );

  /// 主题曲段首 / 段尾，画进进度条章节刻度层（与容器章节合并）。
  final ValueNotifier<List<VideoChapter>> _themeSongChapters =
      ValueNotifier<List<VideoChapter>>(const <VideoChapter>[]);

  /// 视频内嵌字体加载器（对齐 mpv attachment 字体）：开视频时抽 MKV 内嵌字体附件注册进
  /// 引擎，字幕 overlay 按 ASS `Fontname` 命中真实字体。内部按视频路径缓存 + 进程级 family
  /// 去重，故可反复调（换集/重开）。见 [_maybeLoadEmbeddedSubtitleFonts]。
  final SubtitleEmbeddedFontLoader _embeddedFontLoader =
      SubtitleEmbeddedFontLoader();

  /// 远端模式（[VideoPlaybackBackend.remote]）下**后端下发**并下载到本地临时文件的那条默认外挂字幕
  /// 路径；无后端默认字幕时为 null。远端没有本地视频文件，字幕菜单不能走
  /// [_currentVideoPath] 的同目录枚举（恒 null → 早返回 → 点了没反应，#2），故单独
  // 后端默认字幕路径（只放后端默认字幕，Xt3RCTPKhX：本机落盘的档案一律在
  // [_episode.importedSubtitleSources]）、host 外挂字幕清单与已下载缓存、「用户已关字幕」标记、
  // YouTube 画质档、远端内嵌轨清单、流是否原样送出源容器 / DV P5 标记、HLS 画质档、
  // 外挂音轨、分离音轨回退流：都是本集状态，在 [VideoEpisodeState]（[_episode]）。

  /// 当前选中的字幕源持久化值（外挂路径 / `embedded:<n>` / `off:`=用户显式关闭哨兵
  /// （[SubtitleTrackOff]，TODO-818） / null=无偏好或远端清字幕）；用于字幕
  /// 源菜单高亮当前项。
  ///
  /// 每次改写都顺带重算「当前档是不是对齐产物 → 调轴归零」
  /// （[_refreshPrimarySubtitleAlignment]）：选源入口散在十来处，挂在写入点上才
  /// 一处不漏。
  String? get _currentSubtitleSource => _currentSubtitleSourceValue;
  set _currentSubtitleSource(String? value) {
    _currentSubtitleSourceValue = value;
    unawaited(_refreshPrimarySubtitleAlignment(value));
    // 手改字幕的覆盖层按「视频 + 字幕源」存：源一变就换成那一份（同上，挂在写入点）。
    _bindSubtitleCueLayer();
    unawaited(_reloadSubtitleCueOverrides());
  }

  String? _currentSubtitleSourceValue;

  /// 当前选中的副字幕源持久化值（TODO-857 / TODO-1312 视频双字幕）：与
  /// [_currentSubtitleSource] 同款四态编码（外挂路径 / `embedded:<n>` / `off:` /
  /// null）。TODO-1312 起副字幕改走 Flutter overlay 副层 cue 流（[VideoPlayerController.
  /// setSecondaryCues]，可逐字符查词），不再 libmpv `secondary-sid` 自渲染；持久化格式
  /// 沿用不变。恢复仅支持内嵌轨。用于副字幕源菜单高亮当前项。
  String? _currentSecondarySubtitleSource;

  /// 当前选中的音轨 id（libmpv `AudioTrack.id`）；null=未选过跟随默认。
  /// 多集换集时复用同一值（用户选了日语音轨，每集都用日语）。
  String? _currentAudioTrackId;

  /// 在途的选音轨：切上了才落库（[_selectAudioTrack]）。
  final AudioTrackChoiceCommit _audioChoiceCommit = AudioTrackChoiceCommit();

  /// HLS 画质（TODO-1158）：当前视频若是 HLS master playlist（m3u8 直链，含多档码率
  /// variant），[_episode.hlsMasterUri] 记 master URL、[_episode.hlsVariants] 是解析出的档位（高到低
  /// 排序）、[_episode.selectedHlsVariantIndex] 是当前选中档（-1=自动/master ABR）。非 HLS /
  /// media playlist 时三者为空态（无画质菜单）。切档走 [_switchHlsVariant]（换 variant
  /// URL 重载，保持播放位置）。[VideoEpisodeTaskKind.hlsDetect] 是异步探测去重位（换片时旧探测结果丢弃）。
  /// 三者在 [VideoEpisodeState]（`hlsMasterUri` / `hlsVariants` / `selectedHlsVariantIndex`）。

  /// 当前这条流随载入外挂的可选音轨（在线源 `Video.audioTracks`，EXlaIL2eKQ）。与
  /// [_episode.hlsMasterUri] 同一生命周期：每次常规载入（`detectHls: true`，新视频 / 换集）按
  /// 本次参数重记，画质切档等「同一条流换 URL 重载」的 [_applyLoad] 从这里取回并原样
  /// 传下去——控制器每次 load 都会清空上一片的外挂轨，不传就丢（纯视频流切档后无声）。
  /// 在 [VideoEpisodeState.streamExternalAudioTracks]。

  /// 互联「自动」画质档的自适应：每秒喂一拍播放器状态，卡了就降档、一直富余就升档。
  /// 判据全在 [AdaptiveQualityController]（纯逻辑、可单测），这里只负责采样与执行。
  final AdaptiveQualityController _adaptiveQuality =
      AdaptiveQualityController();
  Timer? _adaptiveQualityTimer;

  /// 已为它记过 seek 代价的那次 seek（[_noteAdaptiveSeek]，按身份去重）。
  SeekRequest? _adaptiveNotedSeek;

  /// 自适应期间订阅的 seek 收场（两拍之间发出又收场的 seek 也要记）。
  StreamSubscription<SeekSettlement>? _adaptiveSeekSettledSub;

  /// 停掉自适应采样：计时器与 seek 收场订阅同生同灭（订阅在 `_restartAdaptiveQuality`
  /// 里建，退订与字段声明放在同一处）。
  void _stopAdaptiveQuality() {
    _adaptiveQualityTimer?.cancel();
    _adaptiveQualityTimer = null;
    unawaited(_adaptiveSeekSettledSub?.cancel());
    _adaptiveSeekSettledSub = null;
    _adaptiveNotedSeek = null;
  }

  /// 自适应正在换档（重取流是异步的，期间不再喂采样，免得一次卡顿被连算两次）。
  bool _adaptiveQualitySwitching = false;

  /// YouTube 画质档（用户报「YouTube 没法调画质」）：与 HLS 画质并行的一套状态，**懒解析**
  /// ——用户点开画质菜单时才经 [UrlStreamVideoClient.youtubeQualityVariants] 填 [_episode.youtubeVariants]
  /// （起播那次 getManifest 已算好就直接用，没有才现取一次）
  /// （各档 video-only 流，高→低）。[_episode.selectedYoutubeVariantIndex] 当前选中档（-1=自动=解析器
  /// 默认最佳）；[_episode.youtubeVariantsAudioUrl] 分离音轨（切档保持同一音频）；[_episode.youtubeVariantsLoading]
  /// 解析中（画质侧栏显 spinner）。切档走 [_switchYoutubeVariant]（换 video-only URL + 同音轨重载，
  /// 保持播放位置 + 现有字幕 cue）。非 YouTube 时恒空。
  /// 这些都在 [VideoEpisodeState]（[_episode]）：`youtubeVariantsDefaultIndex` 是「自动」
  /// 档的下标（解析器默认最佳挑选，avc1≤1080p），`youtubeVariantsResolved` 是「已解析
  /// 空档」哨兵（muxed-only 视频不必每次点开画质菜单都重复 getManifest）。
  /// 本集分离音轨打不开时的回退流（自带音轨的 muxed 流，见
  /// [separatedAudioFallbackStreamUrl]）；null = 无可回退，只能提示无声。每集起播重算，
  /// 在 [VideoEpisodeState.separatedAudioFallbackUrl]。

  /// 会挂分离音轨的载入（远端起播 / YouTube 切档 / 音轨回退）的在途记账、被拒回退与
  /// 「本集分离音轨已被拒」。在途期间音轨失败只由控制器记账
  /// （[VideoPlayerController.externalAudioTrackFailed]），等这程载入收尾后再处理——避免在
  /// `_applyLoad` 半途再起一程 `_applyLoad`（首开时 `_controller` 尚未落定，会新建出第二个
  /// 控制器）。在途按令牌归属最新那程、回退按 [_episodeSlot] 作废，见
  /// [SeparatedAudioLoadGuard]。
  late final SeparatedAudioLoadGuard _separatedAudio = SeparatedAudioLoadGuard(
    currentEpisodeSeq: () => _episodeSlot.current,
    isAlive: () => mounted,
  );

  bool _clipExportMarking = false;
  bool _clipExporting = false;
  int? _clipExportStartMs;
  String? _clipExportStartPath;
  int? _clipExportStartAudioStreamIndex;
  // 标记起点时快照的真实音轨条数，作 ffmpeg `-map 0:a:N` 的下标上界（BUG-345）。
  int? _clipExportStartAudioStreamCount;

  /// 音画延迟（毫秒）：字幕 cue 同步偏移，跨重启保留；换集复用同一值。
  ///
  /// 这是**生效值**。当前主字幕是按内嵌轨对齐的产物时（[_primarySubtitleAligned]）
  /// 它从 0 起算、改动只在本次会话生效不落盘，持久化的调轴暂存在
  /// [_delayBeforeAlignedSubtitleMs]，换回别的字幕档时恢复。
  int _delayMs = 0;

  /// 当前主字幕档是不是按内嵌字幕轨对齐写下的产物（subtitle_alignment_backup.dart
  /// 的登记），由 [_refreshPrimarySubtitleAlignment] 维护。
  bool _primarySubtitleAligned = false;

  /// 对齐产物生效期间暂存的持久化调轴（系列级 / 本集）。
  int _delayBeforeAlignedSubtitleMs = 0;

  /// 本次载入读字幕解析 cue 时顺手算好的「是不是对齐产物」（video-20）：载入链上的
  /// 对齐检查遇到同一路径就直接用它，不再把刚读过的字幕整份重读一遍算哈希。只在
  /// 一次载入内有效——[_applyLoad] 收尾时清掉，之后的检查（对齐写盘、换源）照常读盘。
  ({String path, Future<bool> aligned})? _loadAlignmentHint;

  /// 副字幕独立调轴（毫秒，TODO-2837 主副字幕分开调轴）：null = 未单独设置 =
  /// 跟随 [_delayMs]（v86 前「主副共用一个 offset」行为）；非 null = 副轨独立偏移
  /// （主副字幕轴不同源时各调各的）。两层持久化镜像 [_delayMs]（per-book
  /// `VideoBooks.secondaryDelayMs` + 合集级 `MediaCollections.secondarySubtitleDelayMs`），
  /// 换集复用同一值。远端播放恒 null（host 不下发副轨偏移，副字幕也不参与远端流）。
  int? _secondaryDelayMs;

  /// 播放倍速：用户在设置面板调，跨重启保留；换集复用同一值（速度记忆）。
  double _playbackSpeed = 1.0;
  double? _longPressPreviousSpeed;

  /// 长按拖动调速的基准速（长按起点的固定加速速，TODO-338）。非空表示正处于一次长按
  /// 调速手势中；横向拖动以此为基准连续加减，松手清空。
  double? _longPressDragBaseSpeed;

  /// 键盘按住/手柄翻转的临时倍速是否进行中（用户请求：与手机长按画面同语义）。
  /// 与手势长按共用 [_longPressPreviousSpeed] 恢复位，此标志区分恢复权归属：
  /// true 时恢复只走 [_releaseHoldSpeed]，手势松手不越权恢复。
  bool _holdSpeedActive = false;

  /// 键盘按住临时倍速的触发键（非空 = 正按住中）。keyup/repeat 只按此键识别、
  /// 不看修饰键，按住期间先松修饰键也不会把倍速卡在加速态。
  LogicalKeyboardKey? _holdSpeedTriggerKey;

  /// 手柄按住临时倍速的触发按钮（非空 = 正按住中，BUG-3330）。与键盘触发键同一个
  /// 状态机 [resolveHoldSpeedTransition]，松开沿来自 Android 原生 KeyUpEvent 或桌面
  /// 轮询的 [GamepadButtonReleaseIntent]。
  GamepadButton? _holdSpeedGamepadButton;

  /// 快进键「短按快进、长按临时倍速」（[VideoAsbplayerConfig.holdSeekForwardSpeed]）
  /// 正按住的那个键（非空 = 按下沿已接管、还没松开）。重复 / 松开只认此键。
  LogicalKeyboardKey? _seekHoldKey;

  /// 按住达到 [kVideoSeekForwardHoldThreshold] 的计时器；到点仍按着就进入临时倍速。
  Timer? _seekHoldTimer;

  /// 这次快进键按住是否真的接管了临时倍速。只有它接管的才由它松开恢复——键盘 E /
  /// 手柄 / 手势已占着临时倍速时，[_engageHoldSpeed] 不接管，松开也不越权恢复。
  bool _seekHoldEngaged = false;

  /// TODO-1154：长按倍速指示徽章的跟随锚点（局部坐标，即 GestureDetector/Stack 同一坐标系
  /// 的 `details.localPosition`）+ 当前速度。非空时在指针上方渲染「Nx」徽章跟手移动
  /// （B 站/YouTube 长按倍速气泡观感），松手清空。**不**复用钉死左上角的 [_showOsd]。
  final ValueNotifier<({Offset position, double speed})?> _longPressSpeedBadge =
      ValueNotifier<({Offset position, double speed})?>(null);

  /// 当前字幕外观（全局偏好快照；设置面板改动后刷新）。
  ///
  /// video-36f：做成 [ValueNotifier]，只有字幕 overlay 经 [ValueListenableBuilder] 订阅。
  /// 设置面板的字幕样式滑条每个采样都走 [VideoQuickSettingsHost.onSubtitleStylePreview]，
  /// 原先那里 `setState` 重建整个播放页（控制条、侧栏、浮层全部重算）；现在只重建字幕层。
  /// 其余读点（剪辑导出、拖拽松手）都是事件时读值，不需要订阅。
  final ValueNotifier<VideoSubtitleStyle> _subtitleStyleNotifier =
      ValueNotifier<VideoSubtitleStyle>(VideoSubtitleStyle.defaults);
  VideoSubtitleStyle get _subtitleStyle => _subtitleStyleNotifier.value;
  set _subtitleStyle(VideoSubtitleStyle style) {
    // 异步载入路径可能在页面释放后才写回样式：notifier 已 dispose，写了会断言。
    if (!mounted) return;
    _subtitleStyleNotifier.value = style;
  }

  /// 「拖拽调整字幕位置」模式开关（TODO-2838）：设置面板入口进入、画面顶部横幅
  /// 「完成」退出。开启时字幕 overlay 让出查词指针面、改挂竖直拖拽（见
  /// [VideoSubtitleOverlay.dragAdjustEnabled]），松手经 [_handleSubtitleDragAdjustEnd]
  /// 写回 [_subtitleStyle] 并持久化。
  bool _subtitleDragAdjustActive = false;

  /// 「调整字幕遮布」模式：设置面板入口进入、顶部横幅「完成」退出。编辑层挂在
  /// chrome 层（[VideoSubtitleMaskEditLayer]），拖动中的矩形经
  /// [_subtitleMaskDraft] 让画面上的遮布实时跟随，松手落偏好。
  bool _subtitleMaskEditing = false;
  final ValueNotifier<Rect?> _subtitleMaskDraft = ValueNotifier<Rect?>(null);

  /// 智能遮布识别器的身份：本机 OCR 模型 key + 该模型是否正在下载。变了（换模型 /
  /// 下载开始或结束）遮布层就重建识别器与采样器，模型刚下载好不必切模式或重进页面。
  late final ValueListenable<String> _smartSubtitleMaskDetectorIdentity =
      DerivedValueListenable<String>(
        Listenable.merge(<Listenable>[
          appModel.prefsRepo,
          _mangaOcrModelDownloads,
        ]),
        () =>
            '${appModel.prefsRepo.mangaOcrLocalModel}|'
            '${_mangaOcrModelDownloads.isActive(_smartSubtitleMaskOcrModel)}',
      );

  MangaOcrModelDownloads get _mangaOcrModelDownloads =>
      ref.read(mangaOcrModelDownloadsProvider);

  MangaOcrLocalModel get _smartSubtitleMaskOcrModel =>
      MangaOcrLocalModel.forPlatform(appModel.prefsRepo.mangaOcrLocalModel);

  /// 「浮条调轴」模式（反馈 JsICLVdq0i）：设置面板收起、画面顶部挂一条只含调轴
  /// 控件的紧凑浮条，字幕区域整片让出来看实时效果。见 layout.part 的
  /// `_buildSubtitleDelayBar`。
  bool _subtitleDelayBarActive = false;
  VideoAsbplayerConfig _asbConfig = VideoAsbplayerConfig.defaults;

  /// Live 9-slot control button layout (TODO-274/312 phase 2). This is loaded
  /// from / saved to [AppModel.videoControlLayout], which shares the legacy pref
  /// key and auto-migrates old v1 blobs via [VideoControlLayout.decode]. The
  /// getter reads [_controlLayoutNotifier] so the current controls builder can
  /// rebuild immediately after [_setVideoControlLayout].
  VideoControlLayout get _controlLayout => _controlLayoutNotifier.value;

  /// 当前生效的沉浸布局（锁定后屏幕左右侧栏的按钮）。
  VideoImmersiveControlLayout get _immersiveControlLayout =>
      VideoImmersiveControlLayout.decode(
        _immersiveControlLayoutJson.value,
        base: _controlLayout,
      );

  /// 桌面端是否把原生窗口锁定为当前视频比例。移动端窗口不可改尺寸。
  /// 初始 false 与偏好默认对齐（回归修复）：偏好快照在 init 赋值前不主动锁窗口，
  /// 消除「赋值前 stale true 抢锁」的瞬态窗口。
  bool _lockWindowAspectRatio = false;
  double? _appliedWindowAspectRatio;

  /// 当前视频被摆在什么形态的窗口里（常规 / 桌面小窗 / 系统画中画）。
  ///
  /// 是 [ValueNotifier] 而不是裸字段：控制条 theme、自绘 mini chrome、底部细进度条
  /// 三处都要在它翻转时立刻重建，而它们分别挂在 controls builder 的不同层级上；
  /// 走 notifier 才能被 [_buildVideoControlsInner] 的 `Listenable.merge` 并进去
  /// （这正是 BUG-391 r5 / BUG-1798 反复踩过的「值改了、theme 不重建」那条坑）。
  final ValueNotifier<VideoMiniSurface> _miniSurface =
      ValueNotifier<VideoMiniSurface>(VideoMiniSurface.none);

  /// 本机是否支持 Android 系统画中画（非 Android 恒 false）。异步问原生，初值保守取
  /// false，问到结果才放出入口——问不到时按「不支持」处理，宁可少一个按钮也不给一个
  /// 按下去什么都不发生的按钮。
  bool _pictureInPictureSupported = false;

  /// 系统画中画进出的订阅。系统可以在 app 完全没参与的情况下把 PiP 关掉（用户点
  /// 关闭、或系统回收），所以 [_miniSurface] 的 PiP 分支**必须**由这条回程驱动，
  /// 不能只在自己调 enter 时自说自话地置位。
  StreamSubscription<bool>? _pictureInPictureSub;

  /// mini 档自绘 chrome 当前是否被唤出（顶部拖动带 + 退出钮、居中大三键）。
  ///
  /// **与 [_videoControlsVisible] 解绑**：小窗常态只剩画面 + 字幕 + 底部细线，
  /// hover 不再唤起任何按钮（用户 2026-09-22：「常态鼠标移到视频就显示一个字幕
  /// 可以来制卡就好，不然感觉太乱了」）。翻它的只有两条路——快捷键
  /// [ShortcutAction.videoToggleMiniChrome]，以及进小窗那次引导性亮相
  /// （[_revealMiniChromeBriefly]）。唤出后不自动淡出：小窗的拖动带是唯一的窗口
  /// 抓手，让它跟计时器赛跑等于拖不动。
  final ValueNotifier<bool> _miniChromeRevealed = ValueNotifier<bool>(false);

  /// 进小窗那次引导性亮相的收起计时器（唯一会自动翻 [_miniChromeRevealed] 的东西）。
  Timer? _miniChromeIntroTimer;

  /// 引导性亮相停留多久。取 3 秒而不是控制条那 2 秒：这一下是**给第一次进小窗的
  /// 用户看「退出钮在右上、拖动带在顶边」**的，比「鼠标刚划过」需要更长的注视时间。
  static const Duration _miniChromeIntroDuration = Duration(seconds: 3);

  /// 本帧控制条该用的密度档。**在 [_buildVideoControls] 的 `LayoutBuilder` 里赋值**，
  /// 因为它依赖的是**播放区实际尺寸**（字幕跳转侧栏是 push-aside 真 `Row` 子列，开着
  /// 它画面会被挤窄，控件该跟着画面缩而不是跟着屏幕不动），而尺寸只有到布局期才知道。
  /// 该 `LayoutBuilder` 的 builder 把整棵 controls 子树都建在自己回调里，所以 theme、
  /// 字幕避让 reserve、细进度条读到的都是**同一帧同一个值**，不存在跨帧漂移。
  VideoControlsDensitySpec _activeControlsDensity = resolveVideoControlsDensity(
    playerSize: Size.zero,
    surface: VideoMiniSurface.none,
  );

  /// 本帧控制条密度档（见 [_activeControlsDensity]）。
  VideoControlsDensitySpec get _controlsDensity => _activeControlsDensity;

  /// 控制条几何的密度缩放系数，**叠在** [_videoUiScale]（界面大小）之上。
  ///
  /// 刻意不折进 [_videoUiScale] 本身：那个 getter 的语义是「用户设置的界面大小」，
  /// 被设置面板 / popover / 剧集面板等一并消费，把「窗口有多小」混进去会让设置面板
  /// 也跟着窗口缩。故密度只在**控制条 theme 与字幕避让**这两处显式相乘。
  double get _controlsDensityScale => _controlsDensity.scale;

  /// 画面缩放/比例模式（窗口 + 全屏 [Video] fit 共用；TODO-152 子B）。新安装默认
  /// contain/适应；init 时读全局偏好快照，已有用户偏好 cover/fill 会按原值恢复，
  /// 设置面板改动经 [_setVideoFitMode] 落盘 + setState 重建 Video。
  VideoFitMode _videoFitMode = VideoFitMode.contain;

  /// Windows HDR 直通 / 10-bit 输出模式（`video_hdr_output.dart`），init 时从
  /// AppModel 读入，随控制器创建下发；改设置经 [_setVideoHdrOutputMode]。
  VideoHdrOutputMode _videoHdrOutputMode = VideoHdrOutputMode.auto;

  bool get _isPlaylist => _episodes.length > 1;

  /// 收藏/制卡是否按集区分：本地每集是独立 VideoBooks 行（bookKey 已唯一定位集，单视频
  /// 语义）→ false；远端多集是 host 单 id → 需按 episodeIndex 区分 → true（统一合集 Phase 3）。
  /// 每集一本书的列表（[_streamBookEpisodes]）同本地：书已唯一定位集。
  bool get _favoriteIsPlaylist =>
      _driver.episodesShareOneEntry && _episodes.length > 1;

  /// 收藏/制卡的集下标锚点：[_favoriteIsPlaylist] 时为当前集，否则 null（单视频语义）。
  int? get _favoriteSectionIndex =>
      _favoriteIsPlaylist ? _currentEpisode : null;

  /// 缓存的 [AppModel] 引用。`appProvider` 是单例（实例不变），在 [initState] 一次
  /// 性读取并缓存。**不能**每次 `ref.read(appProvider)`：浮层层（[buildNestedPopupLayer]）
  /// 在 `LayoutBuilder` 回调里访问 `mixinAppModel`，而 widget 失活（deactivated）后
  /// `ref.read` 会抛「Looking up a deactivated widget's ancestor is unsafe」。缓存实例
  /// 后即使 widget 已失活也安全（BUG: 视频查词关页时崩溃）。
  late final AppModel _appModel = ref.read(appProvider);

  AppModel get appModel => _appModel;

  /// 本页（含各 part）新写的偏好读写走这一个口，不各自 `appModel.prefsRepo`（F7 棘轮）。
  PreferencesRepository get _prefs => _appModel.prefsRepo;

  /// 整体切换配置时，生效键可能早在事务提交时就已通知，随后重载的快照差集为空。
  /// 跟随生效键能同时覆盖全局切换和作品层进出，也不会因无关设置变化而冲掉滑条预览。
  late final ScopedRelease _playbackPrefsRelease;

  /// 起播时缓存进本页、又跟着配置走的全局设置：偏好键 → 按当前生效值重读。起播
  /// （[_restorePagePlaybackPreferences]）全部重读一遍，之后哪个键的生效值变了就重读
  /// 哪个（[_onPlaybackPrefsChanged]）。新增一个这样的缓存只在这里登记。
  ///
  /// 倍速和音量按条目 / 系列记，HDR 输出是本机设置，都不随配置切换，不进这张表。
  late final Map<String, VoidCallback>
  _playbackPrefReaders = <String, VoidCallback>{
    _kSubtitleStylePref: () =>
        _subtitleStyle = VideoSubtitleStyle.decode(_prefs.videoSubtitleStyle),
    'video_asbplayer_config': () =>
        _asbConfig = VideoAsbplayerConfig.decode(_prefs.videoAsbplayerConfig),
    'video_control_customization': () =>
        _controlLayoutNotifier.value = _prefs.videoControlLayout,
    'video_immersive_control_layout': () => _immersiveControlLayoutJson.value =
        _prefs.videoImmersiveControlLayoutJson,
    'video_custom_action_bindings': () =>
        _customActionBindingsNotifier.value = _prefs.videoCustomActionBindings,
    _kLockWindowAspectRatioPref: () =>
        _lockWindowAspectRatio = _prefs.videoLockWindowAspectRatio,
    'video_fit_mode': () => _videoFitMode = _prefs.videoFitMode,
  };

  /// 起播时交给播放器的画面 / 声音设置（mpv 配置与着色器启用集）。生效值一变就重下发给
  /// 活着的播放器，不问是设置面板改的还是切了配置。
  static const Set<String> _kPlayerRenderPrefs = <String>{
    'video_mpv_config',
    'video_shaders_enabled',
  };
  static const String _kSubtitleStylePref = 'video_subtitle_style';
  static const String _kLockWindowAspectRatioPref =
      'video_lock_window_aspect_ratio';

  void _onPlaybackPrefsChanged(Set<String> keys) {
    if (!mounted) return;
    final Set<String> cached = keys
        .where(_playbackPrefReaders.containsKey)
        .toSet();
    for (final String key in cached) {
      _playbackPrefReaders[key]!();
    }
    // 字幕样式只由订阅 [_subtitleStyleNotifier] 的叠层刷新，不为它重建整页（video-36f）。
    if (cached.any((String key) => key != _kSubtitleStylePref)) {
      setState(() {});
    }
    if (cached.contains(_kLockWindowAspectRatioPref)) {
      unawaited(_syncWindowAspectRatioLock());
    }
    _syncDanmakuPrefs(keys);
    if (keys.any(_kPlayerRenderPrefs.contains)) {
      unawaited(_syncPlayerRenderPrefs());
    }
  }

  /// 全屏路由有独立的控件树，窗口侧 setState 到不了它。字幕样式本身由
  /// [_subtitleStyleNotifier] 局部刷新，控件布局与按钮绑定各有 notifier，这里只订其余
  /// 在控件树里直接读的键。
  late final Listenable _videoOverlayPrefs =
      PrefKeysListenable(_prefs.core, const <String>{
        'video_danmaku_style',
        'video_danmaku_block_rules',
        'video_danmaku_max_active',
        'video_danmaku_enabled',
        'video_respect_ass_style',
        'video_subtitle_blur',
        'video_subtitle_obscure_hide',
        'video_subtitle_obscure_reveal',
        'video_secondary_subtitle_blur',
        'video_secondary_subtitle_obscure_hide',
        'video_secondary_subtitle_obscure_reveal',
        'video_asbplayer_config',
      });

  /// 本页的来源后端（架构重构 H7，见 [VideoPlaybackBackend]）：远端条目 / 客户端 / 合集
  /// 成员、网页档会话、流式原盘都在它上面。它就是 [_driver] 持有的那个——后端与 driver
  /// 同一刻换（[_installDriver]），不会错配。
  VideoPlaybackBackend get _backend => _driver.backend;

  /// 本页按来源分的呈现、路由与决策（[_VideoPlaybackDriver]，H7）：首开时按路由参数定下
  /// （[_launchDriver]）；书架流媒体书 / 媒体服务器入库条目 / 在线源入库集在 [_init] 解析
  /// 出客户端、网页档接上站点会话时经 [_installDriver] 换一次。
  late _VideoPlaybackDriver _driver = _launchDriver();

  /// 路由参数直接给出的来源：流式原盘、调用方交进来的远端条目，其余先是本机库书。
  _VideoPlaybackDriver _launchDriver() {
    final RemoteDiscMenuSource? disc = widget.remoteDisc;
    if (disc != null) {
      return _RemoteDiscPlayerDriver(
        this,
        RemoteDiscVideoPlaybackBackend(disc),
      );
    }
    final RemoteVideoInfo? info = widget.remoteInfo;
    final RemoteVideoClient? client = widget.remoteClient;
    if (info != null && client != null) {
      return _RemoteStreamPlayerDriver(
        this,
        RemoteVideoPlaybackBackend(
          launchInfo: info,
          client: client,
          ownsClient: widget.ownsRemoteClient,
          handedOver: true,
          members: widget.remoteCollectionMembers,
          memberClients: widget.remoteCollectionMemberClients,
        ),
      );
    }
    return _LocalPlayerDriver(this);
  }

  /// 正在打开、还没接上会话的网页档控制器：接上前页面退出也由 dispose 收尾（底层合成、
  /// 透明路由）。接上即转成 [_driver]。
  _VideoPlaybackDriver? _pendingDriver;

  /// 换上解析出来的来源（首开 / 重试 / 网页档接上会话）。被取代的后端随即收尾——重试前
  /// 那一程现建的流客户端（连同它的 SSH / http 连接）此前直接被覆盖，再没人关
  /// （BUG-5012）；被取代的 driver 一并收尾。
  void _installDriver(_VideoPlaybackDriver next) {
    final _VideoPlaybackDriver previous = _driver;
    _driver = next;
    if (identical(_pendingDriver, next)) _pendingDriver = null;
    if (identical(previous, next)) return;
    if (!identical(previous.backend, next.backend)) {
      previous.backend.release(_remoteTeardown);
    }
    previous.dispose();
  }

  /// 用到远端客户端的退出收尾（断点落库、停止上报）在途登记，见 [RemoteClientTeardown]。
  final RemoteClientTeardown _remoteTeardown = RemoteClientTeardown();

  /// 手机跳收藏打开的本页没能起播：错误码 `favorite_source_unavailable` 不变（旧版
  /// 手机只认它），[failure] 作 `errorReason` 细分。
  void _reportRemoteFavoriteUnavailable(FavoriteVideoOriginFailure failure) {
    appModel.syncHost.videoRemoteHost.reportError(
      videoRemoteFavoriteSourceUnavailable,
      reason: failure.wireReason,
    );
  }

  /// 本页非远端的一程（本地 / 网页档）的身份：偏好键是本书 + 集下标，不向 host 按集取流。
  EpisodeIdentity _localEpisodeIdentity(String bookUid) => EpisodeIdentity(
    listIndex: _currentEpisode,
    progressKey: EpisodeProgressKey(bookUid, _playingEpisodeIndex),
  );

  /// 「打开就生成字幕」（[VideoFushiPage.subtitleGenerateLaunch]）已经跑过 / 已经说明过为什么
  /// 跑不了：只跑一次（subtitle_generate_launch.part.dart）。
  bool _subtitleGenerateLaunchDone = false;

  /// [_loadSingle] 读库解析出的本视频字幕目标语言标签（见 [_subtitleLanguageTag]）；
  /// null = 这次打开不经 [_loadSingle]（远端 / 串流）。
  String? _resolvedSubtitleLanguageTag;

  /// 本视频打开时自动挑字幕的目标语言标签（`ja` / `zh-Hant` …；空串 = 未知，不猜）。
  ///
  /// 「打开就生成字幕」（[VideoFushiPage.subtitleGenerateLaunch]）带了用户在网页上正看着的
  /// 字幕语言时以它为准：播放页默认选中同一种语言的字幕，它随即成为 AI 校对的参考轨。
  ///
  /// 本机单视频 / 合集里的一集由 [_loadSingle] 读库解析（合集系列字幕语言 > 字幕
  /// 工作台默认语言 > 本视频语言 > 刮削原语言 > 默认内容语言，
  /// [resolveVideoSubtitleLanguageTarget]）；其余入口只有偏好与本视频语言，按同一条
  /// 链现算。此前这里恒为日语（`JapaneseLanguage` 硬编码），韩剧旁的 `.ko.srt` 永远
  /// 不会自动加载。
  String get _subtitleLanguageTag =>
      widget.subtitleGenerateLaunch?.subtitleLanguage ??
      _resolvedSubtitleLanguageTag ??
      resolveSubtitleLanguageTarget(
        explicitSubtitlePreference: appModel.prefsRepo.jimakuDefaultLanguage,
        videoContentLanguage: _declaredContentLanguage,
        globalDefaultContentLanguage: appModel.defaultContentLanguage,
      )?.tag ??
      '';

  void _onSensorHousingEdgeChanged() {
    if (mounted) setState(() {});
  }

  /// 字幕列表可见性变化 → 诊断流水标记（BUG-3888）。
  void _logSubtitleListToggleForDiag() {
    if (!videoDiagEnabledFor(VideoDiagCategory.video, VideoDiagLevel.info)) {
      return;
    }
    videoDiag(
      VideoDiagCategory.video,
      VideoDiagLevel.info,
      _subtitleListVisible.value ? 'subtitle list open' : 'subtitle list close',
    );
  }

  // 进程级注册 / 显示态的撤销（BUG-5604）：都在 initState 登记，挂载半途抛错时随
  // StateResourceScope 的清单按登记逆序撤；正常退场时 dispose 在原来的位置逐条
  // release（前后步骤有依赖，不能挪到 super.dispose 里一起跑）。
  late final ScopedRelease _frameProbeRelease;
  late final ScopedRelease _externalNavigationRelease;
  late final ScopedRelease _playbackRemoteRelease;
  late final ScopedRelease _controllerLookupRelease;
  late final ScopedRelease _miniWindowRelease;
  late final ScopedRelease _handedOverFullscreenRelease;
  late final ScopedRelease _contentFullscreenRelease;
  late final ScopedRelease _exitFlushRelease;
  late final ScopedRelease _displayClaimRelease;

  /// 学习时钟段 dateKey 的统计历法读取器（激活配置，绑在 ProviderContainer 上）：
  /// initState 里取一次，时钟在页面卸载后的收尾 flush 照样能调。
  late final StatCalendar Function() _activeStatCalendar;

  @override
  void initState() {
    super.initState();
    _activeStatCalendar = activeStatCalendarReader(
      ProviderScope.containerOf(context, listen: false),
    );
    // Discord 动态槽位随本页撤销（initState 半途抛错时 dispose 不会来）。
    onTeardown(_presence.dispose);
    // 诊断时间轴（2026-09-22，用户：分析视频为什么卡顿 / 查词为什么卡）。探针自己判
    // 开关，关着时 start() 立即返回、连回调都不注册——默认路径零开销。
    _frameProbe.start();
    _frameProbeRelease = onTeardown(_frameProbe.stop);
    videoDiag(
      VideoDiagCategory.video,
      VideoDiagLevel.info,
      'page open platform=${Platform.operatingSystem}',
    );
    _registerExternalNavigation();
    _externalNavigationRelease = onTeardown(
      () => ExternalMediaNavigation.instance.unregister(this),
    );
    // 字幕列表侧栏按刘海 / 灵动岛所在边让位（BUG-3411）：横屏左 ↔ 右翻转时只有它变。
    listenTo(sensorHousingEdge, _onSensorHousingEdgeChanged);
    listenTo(appFloatingBallPointerInside, _onFloatingBallPointerChanged);
    // 桌面控制通道遥控（`fushi_cli play`）：按路由压栈顺序登记，最上层的视频页优先。
    videoPlaybackRemotes.register(_playbackRemote);
    _playbackRemoteRelease = onTeardown(
      () => videoPlaybackRemotes.unregister(_playbackRemote),
    );
    _attachControllerLookup();
    _controllerLookupRelease = onTeardown(_detachControllerLookup);
    // 不在 initState 读 appModel.prefsRepo.lowMemoryMode（它读 prefsRepo，未初始化会抛；
    // 错误态 smoke 用未初始化 AppModel）。先建空 controller，真实 lowMemory 留到
    // _seedWarmPopup（成功路径、必已初始化）再设——与 base_source_page 同范式。
    _popup = DictionaryPopupController(
      lowMemory: false,
      onLookupStackDepthChanged: recordLookupStackDepth,
      lookupSource: SrsLookupSource.video,
    );
    // TODO-1204：接线查词计数（视频来源，带 bookUid + 剧集标题）。
    attachLookupCounter(_popup);
    _subtitleListVisible.value = widget.initialSubtitleListVisible;
    // cehHSgF04K：换集 / 连播交接沉浸锁定态。必须在下面订阅 [_immersiveLocked] 之前
    // 赋值——控制条可见性由订阅派生，首帧就按锁定态算（不弹控制条、不先闪一下）。
    _immersiveLocked.value = widget.initialImmersiveLocked;
    // 小窗能力探测 + 系统画中画进出回程（见 mini_window.part.dart）。放 initState
    // 是因为入口按钮的显隐必须在首帧就定下来，不能在用户眼皮底下冒出来。
    _initMiniWindowSupport();
    // 小窗所有权 / 画中画订阅：退页必须还原（见 dispose 与 mini_window.part.dart）。
    _miniWindowRelease = onTeardown(() {
      unawaited(_pictureInPictureSub?.cancel());
      _pictureInPictureSub = null;
      _disposeMiniWindow();
    });
    // BUG-2043：从全屏页换集而来 → 认领旧页留下的原生全屏（见 fullscreen.part.dart）。
    _claimHandedOverNativeFullscreen();
    _handedOverFullscreenRelease = onTeardown(
      _releaseHandedOverNativeFullscreen,
    );
    _contentFullscreenRelease = onTeardown(() {
      if (Platform.isWindows) {
        // Abnormal route teardown must never leave the app frame hidden. The
        // normal fullscreen exit releases this owner only after HWND restoration.
        FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: false);
      }
    });
    // TODO-364 单一真相源：字幕避让可见性恒由 media_kit 真实可见性
    // （[_mediaKitControlsVisible]）+ 三个门控派生。订阅这四个输入，任一变化即重派生
    // [_videoControlsVisible]，杜绝旧镜像与真实控制条相位反。
    _mediaKitControlsVisible.addListener(_applyControlsVisibilityFromMediaKit);
    _immersiveLocked.addListener(_applyControlsVisibilityFromMediaKit);
    _videoSidePanel.addListener(_applyControlsVisibilityFromMediaKit);
    _videoControlPopover.addListener(_applyControlsVisibilityFromMediaKit);
    _subtitleListVisible.addListener(_applyControlsVisibilityFromMediaKit);
    // BUG-3888：字幕列表开 / 关落一行诊断标记，导出的流水才能把每秒一窗的帧耗时
    // 与开关时刻逐秒对上。诊断关着时监听里只有一次 isLoggable 判断（常量字符串，
    // 不拼接）。
    _subtitleListVisible.addListener(_logSubtitleListToggleForDiag);
    _episodeListVisible.addListener(_applyControlsVisibilityFromMediaKit);
    _episodeListVisible.addListener(_syncControlsHold);
    // 聊天回放栏与字幕列表同为推挤式侧栏：进 [_hasVideoOverlay]（光标策略）。
    _liveChatVisible.addListener(_applyControlsVisibilityFromMediaKit);
    _videoControlEditMode.addListener(_applyControlsVisibilityFromMediaKit);
    // 学习计时门的页内遮挡输入（侧板 / 布局编辑；剧集列表不盖画面、不停表）。
    _videoSidePanel.addListener(_syncStudyClockLocalCover);
    _videoControlEditMode.addListener(_syncStudyClockLocalCover);
    // 桌面查词窗被关掉：焦点不再「在本 app 的查词窗里」，计时门按真实失焦重判。
    GlobalLookupController.instance.addHiddenListener(_studyClockGate.sync);
    onTeardown(
      () => GlobalLookupController.instance.removeHiddenListener(
        _studyClockGate.sync,
      ),
    );
    // BUG-1798：查词浮层也是 [_hasVideoOverlay] 的输入，与上面六个门控同等订阅——否则弹窗
    // 打开 / 关闭时光标策略不重跑，鼠标悬在弹窗上仍被上一轮的 `cursor: none` 吃掉。
    _lookupOverlayActive.addListener(_applyControlsVisibilityFromMediaKit);
    // TODO-611：侧栏面板锁定不持久化。面板一关闭就把锁复位为 false，下次重开默认未锁
    // ——锁生命周期绑定可见性，关闭路径无需逐个复位。
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    // 拍板台 P9AS-fvjJh：播放中在快捷设置里开关「竖屏时显示字幕列表」立即换版式。
    _portraitSubtitleListPref = _prefs.videoPortraitSubtitleList;
    listenTo(_prefs, _onPortraitPrefsChanged);
    _liveChatShowAuthorPref = _prefs.videoLiveChatShowAuthor;
    listenTo(_prefs, _onLiveChatPrefsChanged);
    final PrefsCore core = _prefs.core;
    _playbackPrefsRelease = onTeardown(
      () => core.removeChangeListener(_onPlaybackPrefsChanged),
    );
    core.addChangeListener(_onPlaybackPrefsChanged);
    _exitFlushCallback = ExitFlushRegistry.instance.register(
      _flushAllForProcessExit,
    );
    _exitFlushRelease = onTeardown(() {
      final ExitFlushCallback? exitFlush = _exitFlushCallback;
      if (exitFlush != null) {
        ExitFlushRegistry.instance.unregister(exitFlush);
        _exitFlushCallback = null;
      }
    });
    // BUG-2105：先登记「本页持有进程级显示态」（横屏锁 / 系统栏回调 / macOS 交通灯），
    // 再去设这三件。换集的窗口模式分支用 `pushReplacement`，旧页 dispose 晚于本页
    // initState —— 登记表让旧页释放时看到「还有人持有」而不还原，否则新页刚设好的
    // 横屏锁被放宽成含竖屏（旋转锁定下当即翻竖屏 = 掉出全屏）、刚注册的系统栏回调被
    // 置空。见 [VideoDisplayClaim] 与 [_releaseVideoDisplayClaim]。
    VideoDisplayClaim.claim(this);
    _displayClaimRelease = onTeardown(_releaseVideoDisplayClaim);
    // TODO-658/BUG-383: 监听系统栏真实可见性，喂 [_videoBottomSystemInset] 的门控
    // （隐栏归零、可见才避让），根治手势导航下进度条被恒非零 viewPadding 顶高。
    _registerSystemBarsVisibilityCallback();
    // 以下异步任务一起跑完就撤不回来（只认 mounted，而 initState 半途抛错的孤儿
    // State 的 mounted 恒为 true），所以放在同步装配全部完成之后（BUG-5602 /
    // BUG-5604）。方向锁 / 沉浸隐栏仍在 [VideoDisplayClaim.claim] 之后（它们先查
    // `VideoDisplayClaim.owns`）。
    // 上次没写完的「看完再制卡」列表：进页就把角标亮出来（best-effort）。
    unawaited(_refreshStagedMineCount());
    // TODO-057: 进入视频即快照系统屏幕亮度（移动端），供亮度手势初值与退出还原；
    // 桌面 no-op。
    unawaited(_ensureEnterBrightness());
    // TODO-099 → 拍板台 P9AS-fvjJh：进入视频页按方向策略锁方向（默认横屏；设置可改
    // 按视频比例 / 跟随旋转），退出 [dispose] 还原；桌面 no-op。
    unawaited(_applyVideoOrientationLock());
    // BUG-973 的「进页隐藏 / 退页恢复 macOS 交通灯」已删除：macOS 改用自绘 MD3 顶栏
    // 后，`main()` 启动时就把三个圆点永久隐藏了（`windowButtonVisibility: false`），
    // 视频页再隐藏一次是重复，退页恢复更会把它们放回来（正是 BUG-973 的症状）。
    // 唯一仍需重申的时机是「退出原生全屏」——AppKit 重建标题栏视图会复位
    // `isHidden`，那条重申留在 [_exitVideoNativeFullscreen] 与
    // [FushiDesktopTitleBar] 的全屏监听里。
    // TODO-158/BUG-219: 进入视频页显式持有「沉浸隐藏系统栏」所有权（移动端）。原先
    // 只靠 [AppModel.openMedia] 在打开媒体时一次性设 immersiveSticky（书 / 视频共用
    // 入口），从不重申 → 后台返回 / 通知栏交互 / 全屏路由后系统栏残留。退出时，
    // 最后一个视频页释放显示态时由 [_releaseVideoDisplayClaim] 还原；桌面 no-op。
    unawaited(_applyVideoImmersiveMode());
    _init();
  }

  /// app 进后台（[AppLifecycleState.inactive]/`.paused`/`.hidden`）时把当前播放
  /// 位置 **await 落库**：dispose 在硬杀进程时不会跑，周期保存是 fire-and-forget
  /// 且后台定时器会挂起。趁 controller 仍存活把退出瞬间位置写穿（对齐阅读器
  /// `_syncAndFlushPosition`）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive:
        // inactive = 失焦（桌面切到别的窗口 / 通知栏下拉 / 多任务切换）：落库即可，
        // 采样不停。计时门按「失焦时仍在播放才计」裁决（用户拍板：切走仍在播照常
        // 计时；停着就停表）。
        _studyClockGate.setUnfocused(true);
        unawaited(_controller?.flushPosition());
        unawaited(_flushPersistedVideoSpeed());
        unawaited(_flushPersistedVideoVolume());
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        // 真后台 / 熄屏：落库 + 暂停观看计时器，避免把后台时长计入。stop() 内部先 flush
        // 退出瞬间的部分窗口（≤60s）再 cancel，不丢已观看时长。
        unawaited(_controller?.flushPosition());
        unawaited(_flushPersistedVideoSpeed());
        unawaited(_flushPersistedVideoVolume());
        _watchTracker?.stop();
        _studyClockGate.setLifecycleStopped(true);
        // BUG-1863：记下「真的进过后台」。移动端在 app 不可见期间可能被系统回收硬件
        // 解码器，回来后解码从非关键帧继续、参考帧缺失 → 静止区域被 libavcodec 的
        // error concealment 填成中性灰。`inactive` 不置这个标记（那期间 app 仍持有
        // 解码器，白白刷新只是给用户一次无谓卡顿）。
        _enteredRealBackground = true;
        // BUG-2544：只有真后台的终态 `paused` 才暂停播放，`hidden` 不暂停——移动端
        // 它只是 `paused` 前的过渡态（framework 补全的中间状态），桌面它则是「窗口
        // 最小化」的终态，那里历来不暂停视频。判据与取舍见
        // [VideoFushiPage.shouldPauseForBackground]。
        if (state == AppLifecycleState.paused) _pauseForBackground();
      case AppLifecycleState.resumed:
        // 拍板台 42UUu_kcwD-media：后台放声音那段结束——让出系统媒体会话、字幕字数
        // 恢复计数。排在重启采样与计时门之前，回前台的时长按前台口径记。
        _leaveBackgroundAudio();
        // 回前台：先重启位置采样，再按计时门续表（仍被盖住 / 手动暂停就不续；时钟
        // start() 重锚 tick 起点与空闲基准，后台那段不入账）。
        _watchTracker?.start();
        _studyClockGate.setUnfocused(false);
        _studyClockGate.setLifecycleStopped(false);
        // 拍板台 42UUu_kcwD：后台继续放声音时挂起的视频轨先还原，**排在解码链刷新
        // 之前**——刷新是原地 seek，轨还关着时 seek 重建不了画面。未挂起时 no-op。
        unawaited(_controller?.resumeVideoAfterBackground());
        // BUG-1863：从真后台回来先把视频解码链重建一次（详见
        // [VideoPlayerController.shouldRefreshDecodeOnResume] 的判据与机制说明）。
        _refreshDecodeAfterResumeIfNeeded();
        // BUG-2544：把进后台时我们停下的播放续上。**排在解码刷新之后**：那条刷新是
        // 把播放头 seek 回原地重建解码链，先续播会让用户看见一小段用残缺参考帧解出的
        // 灰画面，再被 seek 打断。两条都是 fire-and-forget 的命令，libmpv 按下发顺序
        // 执行，故这里的先后就是实际先后。
        _resumeAfterBackgroundIfNeeded();
        // TODO-158/BUG-219: 回前台重申沉浸隐藏系统栏（移动端）。后台 / 通知栏下拉 /
        // 多任务切回后 Android 会把系统栏恢复显示，immersiveSticky 只在进入时设一次
        // 不会自动复申 → 这里主动重设，保证「一直隐藏」。桌面 no-op。
        unawaited(_applyVideoImmersiveMode());
        // 切窗 / 系统对话框返回（TODO-040 ①）：窗口重新激活时若键盘所有权仍属
        // 本页（页面或其全屏路由是当前路由、无查词浮层），把焦点收回视频——
        // OS 层焦点丢失后 Flutter 不保证归还到原节点。
        _focusOwnership.reclaim(FocusReclaimCause.appResumed);
      case AppLifecycleState.detached:
        break;
    }
  }

  /// BUG-1863：从真后台回前台后重建一次视频解码链（消除「静止的地方变成灰色」）。
  ///
  /// **每一次真后台返回都刷，不是「检测到灰了才刷」**——解码器被系统回收没有可读信号，
  /// 判据 [VideoPlayerController.shouldRefreshDecodeOnResume] 只排除「刷了没用 / 刷了
  /// 有害」的场合，不判断「这次是否真的需要」。取舍与代价见该判据的文档。
  ///
  /// 标记**无条件**清掉，判据不成立只是这一轮不刷新，不能让它攒到下一次 resume 才放
  /// （那会变成「某次切窗后莫名 seek 一下」）。刷新本身 fire-and-forget：它只是把播放
  /// 头 seek 回原地，失败（player 已释放 / 流不可 seek）也没有需要回滚的状态。
  void _refreshDecodeAfterResumeIfNeeded() {
    final bool wasBackgrounded = _enteredRealBackground;
    _enteredRealBackground = false;
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final int? durationMs = controller.durationMs;
    if (!VideoPlayerController.shouldRefreshDecodeOnResume(
      enteredRealBackground: wasBackgrounded,
      hasVideo: controller.hasFirstFrame,
      seekable: durationMs != null && durationMs > 0,
    )) {
      return;
    }
    unawaited(controller.refreshDecodeAfterResume());
  }

  /// BUG-2544：进真后台（`paused`）时暂停播放，并记下「回来要续」。
  ///
  /// 判据 [VideoFushiPage.shouldPauseForBackground] 读的是**暂停前那一刻**的
  /// [VideoPlayerController.isPlaying]：用户自己按了暂停再切走的，这里不置标记，
  /// 回前台也就不会被凭空播起来。fire-and-forget：pause 失败（player 已释放）没有
  /// 需要回滚的状态，最坏是回前台多发一次无害的 play。
  void _pauseForBackground() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (!VideoFushiPage.shouldPauseForBackground(
      isPlaying: controller.isPlaying,
      hasNativePlayer: controller.hasNativePlayer,
    )) {
      return;
    }
    // 拍板台 42UUu_kcwD：开着「后台继续播放声音」时不暂停，只挂起视频轨（`vid=no`，
    // 理由见 [VideoPlayerController.suspendVideoForBackground]），回前台在
    // `resumed` 分支还原。不按住播放：没停过，回来也就不必续播。
    // 制卡试听不是在看片：不带进后台，走下面按住那条停掉。
    if (!controller.isRangePreviewing &&
        VideoFushiPage.shouldKeepAudioInBackground(
          backgroundPlayEnabled: appModel.prefsRepo.videoBackgroundPlay,
          isMobile: isMobilePlatform,
        )) {
      unawaited(controller.suspendVideoForBackground());
      _enterBackgroundAudio(controller);
      return;
    }
    _playbackHolds.acquire(PlaybackHoldReason.background, pause: true);
  }

  /// 拍板台 42UUu_kcwD-media：进入「后台继续放声音」。
  ///
  /// - 系统媒体会话：认领 [MediaSessionOwner.video]（正在放的有声书 / 音乐被抢走、
  ///   暂停），挂锁屏 / 通知卡，耳机键与锁屏按钮发到本页播放器；Android 由此进媒体
  ///   前台服务，进程后台放声音不被回收；来电等打断暂停、打断结束续播。
  /// - 学习统计：与有声书后台听书同一口径（BUG-2558）——生命周期这一刻刚把采样与
  ///   时钟停了（`paused` / `hidden` 分支），这里按「失焦但在播」重新放行：只要还在
  ///   出声就计时长，锁屏上按了暂停即停表；不计字幕字数（没有画面）。
  void _enterBackgroundAudio(VideoPlayerController controller) {
    if (_backgroundAudioActive) return;
    _backgroundAudioActive = true;
    _watchTracker
      ?..countSubtitleChars = false
      ..start();
    _studyClockGate.setUnfocused(true);
    _studyClockGate.setLifecycleStopped(false);
    final AudioController audio = appModel.audioCtrl;
    final VideoBackgroundMediaSession session = _backgroundMediaSession ??=
        VideoBackgroundMediaSession(
          seat: audio.seat(MediaSessionOwner.video),
          handler: () async {
            await audio.initialiseHandler();
            return audio.audioHandler;
          },
          controls: VideoMediaSessionControls.of(audio),
          fullNotification: () => appModel.prefsRepo.showMediaNotification,
          holds: _playbackHolds,
        );
    unawaited(
      session.engage(
        _backgroundMediaTargetFor(controller),
        _backgroundMediaInfo,
      ),
    );
  }

  /// 回前台：让出系统媒体会话（撤通知卡、结束前台服务），字幕字数恢复计数。
  /// 视频轨的还原与计时门的复位由 `resumed` 分支照常做。
  void _leaveBackgroundAudio() {
    if (!_backgroundAudioActive) return;
    _backgroundAudioActive = false;
    _watchTracker?.countSubtitleChars = true;
    unawaited(_backgroundMediaSession?.release());
  }

  VideoControllerMediaSessionTarget _backgroundMediaTargetFor(
    VideoPlayerController controller,
  ) {
    final VideoControllerMediaSessionTarget? cached = _backgroundMediaTarget;
    if (cached != null &&
        identical(_backgroundMediaTargetController, controller)) {
      return cached;
    }
    _backgroundMediaTargetController = controller;
    return _backgroundMediaTarget = VideoControllerMediaSessionTarget(
      controller,
      // 锁屏「上 / 下一句」与底栏同名按钮同一条：无字幕时按设置的秒数跳。
      skipSeekSeconds: () => _asbConfig.seekSeconds,
    );
  }

  /// 锁屏卡内容：标题 = 当前这一集，副标题 = 作品名（与标题相同则不重复），
  /// 封面 = 本机封面文件。每次推卡现取，后台连播换集时跟着换。
  VideoMediaSessionInfo _backgroundMediaInfo() {
    final String episode = (_title ?? '').trim();
    final String work = (_playlistTitle ?? '').trim();
    final String title = episode.isNotEmpty ? episode : work;
    return VideoMediaSessionInfo(
      title: title.isEmpty ? 'Fushi' : title,
      subtitle: work.isEmpty || work == title ? null : work,
      artUri: _backgroundMediaCoverUri(),
    );
  }

  /// 只读缓存：卡片信息在每次控制器 notify 时同步现取，不能在这里碰文件系统——封面
  /// 常落在网络盘（BUG-3756），冷目录一次同步 stat 就是数秒的 UI 冻结。缓存未命中先不
  /// 带封面，交给 [_probeBackgroundMediaCover] 异步探测，探完再把卡片重推一次。
  Uri? _backgroundMediaCoverUri() {
    final String? path = rootRegistry.tryResolveNullable(_bookRow?.coverPath);
    if (path == null || path.isEmpty) return null;
    final ({String path, Uri? uri})? cached = _backgroundMediaCover;
    if (cached != null && cached.path == path) return cached.uri;
    _probeBackgroundMediaCover(path);
    return null;
  }

  void _probeBackgroundMediaCover(String path) {
    if (_backgroundMediaCoverProbing == path) return;
    _backgroundMediaCoverProbing = path;
    unawaited(() async {
      final File file = File(path);
      final bool exists = await file.exists();
      // 探测期间换了集（封面路径变了）或已离页：这次结果作废，由新路径自己的探测接手。
      if (!mounted || _backgroundMediaCoverProbing != path) return;
      _backgroundMediaCoverProbing = null;
      _backgroundMediaCover = (path: path, uri: exists ? file.uri : null);
      if (exists) _backgroundMediaSession?.refreshInfo();
    }());
  }

  /// BUG-2544：回前台（`resumed`）时把上面停下的播放续上。
  ///
  /// 后台这一份持有**无条件**放手（与 [_refreshDecodeAfterResumeIfNeeded] 同一纪律）：
  /// 这一轮不续播也不能让它攒到下一次 resume——那会变成「某次切窗后视频莫名自己
  /// 播起来」。查词浮层 / 选词光标仍按着时不续播，由它们放手时续
  /// （[PlaybackHoldSet.release]）。
  void _resumeAfterBackgroundIfNeeded() {
    _playbackHolds.release(PlaybackHoldReason.background);
  }

  /// 进程退出统一 flush（TODO-086/BUG-191）。把当前播放位置写穿（[flushPosition]
  /// 读 libmpv position，退出期 player 仍存活，安全），并 stop 观看计时器把退出
  /// 瞬间的部分观看窗口落库。两步都 await，退出路径据此保证统计/进度在 exit(0)
  /// 前提交。未 load（无 controller / tracker）时 no-op 安全。
  Future<void> _flushAllForProcessExit() async {
    await _flushPersistedVideoSpeed();
    await _flushPersistedVideoVolume();
    await _audioChoiceCommit.flush();
    await _controller?.flushPosition();
    await _watchTracker?.stop();
  }

  /// TODO-1063: 解析并应用绑定到视频（媒体类型 'video'）的 profile。
  /// 优先 per-book（[_activeBookUid]）绑定，其次媒体类型级 'video' 绑定，
  /// 都无则维持当前活跃 profile。镜像 [_ReaderAudiobook._resolveAndApplyProfile]
  /// 的非致命范式：失败只记日志、不打断视频加载。
  Future<void> _resolveAndApplyVideoProfile() async {
    // 语言级绑定要读内容语言（这一集自己的 > 作品默认的）。本方法与视频加载并行跑，
    // 那边的 `_bookRow` 此刻还没赋值，所以这里自己读一次。两档都没有（远端视频没有
    // 本地行、也不在设了语言的合集里）→ null → 语言级整级跳过，落到 'video' 媒体
    // 类型绑定。
    //
    // 查询失败必须与 enterWorkSession 一样非致命：这条链绝不能打断视频加载。
    ({ProfileMediaKind mediaType, String? languageTag}) profile = (
      mediaType: ProfileMediaKind.video,
      languageTag: null,
    );
    try {
      profile = await resolveVideoProfileContext(
        appModel.database,
        _activeBookUid,
        collectionId: widget.playlistCollectionId,
      );
    } catch (e, st) {
      debugPrint('[VideoFushi] 读内容语言失败（非致命，退回媒体类型绑定）: $e\n$st');
    }
    await ref
        .read(profileViewModelProvider.notifier)
        .enterWorkSession(
          owner: this,
          bookUid: _activeBookUid,
          languageTag: profile.languageTag,
          mediaType: profile.mediaType,
        );
    // 反馈 kEFPY4cuKZ：字幕样式随作品级配置走。会话与视频加载并行解析，加载那边可能已经按
    // 全局样式解码过一次（_subtitleStyle），会话就绪后按生效值重取。
    if (!mounted) return;
    setState(() {
      _subtitleStyle = VideoSubtitleStyle.decode(
        appModel.prefsRepo.videoSubtitleStyle,
      );
    });
  }

  /// TODO-1213：切换加载阶段并刷新加载态 UI（mounted 守卫）。离开「下载字幕」阶段时
  /// 一并清字幕进度（其它阶段无确定性进度，转 indeterminate）。
  void _setLoadingPhase(_VideoLoadPhase phase) {
    if (!mounted) return;
    setState(() {
      _loadingPhase = phase;
      if (phase != _VideoLoadPhase.downloadingSubtitle) {
        _subtitleProgress = null;
      }
    });
    if (_remoteSwitchPhase.value != null) _remoteSwitchPhase.value = phase;
  }

  /// TODO-1276/1297：首开时武装「就绪即挂载 [Video]」的监听 + 兜底定时器。
  ///
  /// [controller] 在宽高流（首帧解码出画）或缓冲流翻转时 [notifyListeners]，
  /// [_promoteVideoReadyOnFirstFrame] 据此重评 [isReadyForFirstPaint]（首帧已出画且
  /// 缓冲结束），就绪后把 [_videoReadyToShow] 翻真、挂载 media_kit（此刻已有帧、不缓冲
  /// → 单圈，不会接力出第二个缓冲圈）。若始终不就绪（解码异常机型 / 纯音频容器 /
  /// 缓冲久拖），[_firstFramePromoteTimer] 兜底超时仍切给 media_kit，绝不无限转圈。
  /// 幂等：重复武装先撤销旧监听/定时器。
  void _armFirstFramePromotion(VideoPlayerController controller) {
    _firstFramePromoteTimer?.cancel();
    controller.removeListener(_promoteVideoReadyOnFirstFrame);
    controller.addListener(_promoteVideoReadyOnFirstFrame);
    _firstFramePromoteTimer = Timer(
      const Duration(milliseconds: 2500),
      () => _promoteVideoReadyOrDiagnose(controller),
    );
  }

  /// BUG-2441：首帧兜底到点时的**分流**——「首帧还没解码出来」与「媒体压根没打开」
  /// 是两件事，此前都被同一个无条件 `_promoteVideoReady()` 当成前者处理。
  ///
  /// 后者才是用户看到的那个形状：libmpv 没打开成功 → 永远不会有首帧 → 2.5 秒一到
  /// 照样挂载画面 → 黑屏 ＋ 整套控件 ＋ `00:00 / 00:00` ＋ 零提示。
  ///
  /// 分流后：媒体活着就照旧 promote（慢解码不该被误判成失败）；没打开则再给一段
  /// 宽限（[_kMediaOpenGraceMs]，覆盖慢盘 / 大容器 / 冷启动），宽限内一旦打开就正常
  /// 走下去，到点仍没打开才判失败——给原因、给重试与返回入口。
  ///
  /// **超时判失败只用于本地文件**：网络流 / 互联对端的 open 耗时受对端与链路支配，
  /// 弱网下首个分片握手拖过宽限是正常的；直播流更是 duration 恒 0、只能等 position
  /// 推进才证明活着。对它们维持旧行为（到点 promote，交给 media_kit 自己的缓冲圈继续
  /// 等），否则就是拿一条 15 秒的硬线把本来能播的流判死——那是行为倒退。
  void _promoteVideoReadyOrDiagnose(VideoPlayerController controller) {
    if (!mounted) return;
    if (controller.mediaOpened) {
      _promoteVideoReady();
      return;
    }
    if (controller.videoPath == null) {
      // 非本地文件：先让位给 media_kit 自己的缓冲圈（弱网慢握手是正常的），另给一段
      // 以 mpv network-timeout 为基准的宽限，用尽仍没打开才判失败（可自愈）。
      _promoteVideoReady();
      _armNetworkOpenDiagnosis(controller);
      return;
    }
    _firstFramePromoteTimer = Timer(
      const Duration(milliseconds: _kMediaOpenGraceMs),
      () {
        if (!mounted) return;
        // 页面这期间可能已经换了 controller（换集 / 重试）：旧定时器不得打翻新一程。
        if (!identical(_controller ?? _pendingController, controller)) return;
        if (controller.mediaOpened) {
          _promoteVideoReady();
          return;
        }
        // 走到这里 mediaOpened 必为 false、videoPath 必非空（上面两个分支已分流），
        // 故本判据剩下的唯一作用是「页面已在别的失败/缺失态里就别再盖一层」——那种
        // 情况下什么都不做，**尤其不能 promote**（那等于把失败页换成黑画面）。
        if (!VideoPlayerController.shouldDiagnoseMediaNeverOpened(
          mediaOpened: controller.mediaOpened,
          isLocalFile: controller.videoPath != null,
          alreadyFailed: _failed,
          missingResource: _missingResource,
        )) {
          return;
        }
        _firstFramePromoteTimer = null;
        // 走到这里 = 本地文件、给足 15 秒、duration 与 position 自始至终是 0。
        // 首帧监听**故意保留**：媒体若在之后才真打开，[_promoteVideoReadyOnFirstFrame]
        // 会把失败态自愈掉（见那里），不必让用户手动点重试。
        ErrorLogService.instance.log(
          'VideoFushi.mediaNeverOpened',
          'media never opened within ${2500 + _kMediaOpenGraceMs}ms '
              '(duration/position stayed 0); '
              'lastPlayerError=${_lastPlaybackErrorMessage ?? "<none>"}',
          StackTrace.current,
        );
        setState(() {
          _failed = true;
          _failureHealsOnOpen = true;
          // 文案固定用「打不开」，不拿 mpv 的原始错误文本去过 [_describeLoadFailure]
          // ——那是给 Dart 异常设计的裸子串匹配，mpv 文本里带路径，
          // `\\NAS\Network Share\…` 会命中 'network' 报成网络故障、文件名含
          // `Private` 会命中 'private' 报成「受限」，把本地文件问题指向错误方向。
          _failReason = t.video_load_failed_not_opened;
        });
        if (widget.initialRemoteFavorite != null) {
          _reportRemoteFavoriteUnavailable(
            FavoriteVideoOriginFailure.playbackFailed,
          );
        }
      },
    );
  }

  /// 网络流的「压根没打开」判定（见 [_kNetworkMediaOpenGraceMs]）。判失败后保留首帧
  /// 监听：媒体若之后才真打开，[_promoteVideoReadyOnFirstFrame] 会把失败态自愈掉。
  void _armNetworkOpenDiagnosis(VideoPlayerController controller) {
    _networkOpenDiagnoseTimer?.cancel();
    _networkOpenDiagnoseTimer = Timer(
      const Duration(milliseconds: _kNetworkMediaOpenGraceMs),
      () {
        _networkOpenDiagnoseTimer = null;
        _failNetworkStreamNeverOpened(controller);
      },
    );
  }

  /// 网络流「压根没打开」的落态：[controller] 仍是当前这一程的、媒体确实没打开、页面也没
  /// 在别的失败态里，才置失败。
  void _failNetworkStreamNeverOpened(VideoPlayerController controller) {
    if (!mounted) return;
    if (!identical(_controller ?? _pendingController, controller)) return;
    if (!VideoPlayerController.shouldDiagnoseMediaNeverOpened(
      mediaOpened: controller.mediaOpened,
      isLocalFile: false,
      alreadyFailed: _failed,
      missingResource: _missingResource,
      networkGraceElapsed: true,
    )) {
      return;
    }
    _episode.loadedQuality?.noteNeverOpened();
    ErrorLogService.instance.log(
      'VideoFushi.mediaNeverOpened',
      'network stream never opened '
          '(duration/position stayed 0); '
          '${nativeOpenFailureDiagnosis(_lastPlaybackErrorMessage)}',
      StackTrace.current,
    );
    controller.removeListener(_promoteVideoReadyOnFirstFrame);
    controller.addListener(_promoteVideoReadyOnFirstFrame);
    _markLiveChannelUnavailable();
    setState(() {
      _failed = true;
      _failureHealsOnOpen = true;
      _failReason = t.video_load_failed_not_opened;
    });
    if (widget.initialRemoteFavorite != null) {
      _reportRemoteFavoriteUnavailable(
        FavoriteVideoOriginFailure.playbackFailed,
      );
    }
  }

  /// [VideoPlayerController] 宽高流回调：首帧解码出画后即提升可见态。
  void _promoteVideoReadyOnFirstFrame() {
    // BUG-2441 自愈：[_promoteVideoReadyOrDiagnose] 的超时判失败之后，媒体仍可能真的
    // 打开（慢得离谱的盘 / 冷启动 / 原生侧迟到就绪）。此时必须把失败态收回去——否则
    // 监听照样会把 [_videoReadyToShow] 翻真，而 [_failed] 在 [_buildScaffold] 里优先级
    // 更高，用户就被钉在「打不开」页上，背后画面其实已经在播。
    //
    // 放在最前面：下面那行 `_videoReadyToShow` 提前返回会跳过自愈。
    final VideoPlayerController? active = _controller ?? _pendingController;
    if (_failed &&
        _failureHealsOnOpen &&
        mounted &&
        (active?.mediaOpened ?? false)) {
      setState(() {
        _failed = false;
        _failureHealsOnOpen = false;
        _failReason = null;
        _failTorrentVideo = null;
      });
    }
    if (_videoReadyToShow) return;
    // TODO-1297：就绪 = 首帧已出画**且**缓冲结束（[isReadyForFirstPaint]），而非仅
    // [hasFirstFrame]——否则解码出首帧但仍在缓冲时提前挂载 [Video]，media_kit 缓冲圈
    // 接力显示成「进度条已缓冲但还在加载」的第二个圈。
    if (_controller?.isReadyForFirstPaint ?? false) _promoteVideoReady();
  }

  /// 把 [_videoReadyToShow] 翻真（挂载 [Video]），并撤销首帧监听 + 兜底定时器。
  /// 一次性：已就绪则空转。首帧监听 / 兜底定时器 / 快路径三处都汇聚到此。
  void _promoteVideoReady() {
    if (_videoReadyToShow) return;
    _firstFramePromoteTimer?.cancel();
    _firstFramePromoteTimer = null;
    _controller?.removeListener(_promoteVideoReadyOnFirstFrame);
    if (!mounted) return;
    setState(() => _videoReadyToShow = true);
    // BUG-1266：慢路径必须在这里**补一次**焦点回收，否则本页整段时间都没有键盘所有者。
    //
    // [_videoFocusNode] 挂在 [Video] 上（`layout.part.dart`），而 [_buildScaffold] 用
    // `!_videoReadyToShow` 把首帧未就绪的首开挡在 [_buildLoadingBody] 分支——此刻
    // [Video] 尚未挂载，节点还没 attach 到焦点树。`_openVideo` 结尾那次
    // `reclaimAfterFrame(contentReady)` 正好落在这个窗口里，对孤儿节点
    // `requestFocus()` 是**静默 no-op**（请求直接丢失，无任何报错）。等这里把
    // [Video] 挂上、节点终于 attach 时，却没有人再请求一次焦点，于是焦点滞留在
    // 页面之外：手柄按键不冒泡经过 [_wrapVideoGamepadControls]，本页所有手柄绑定
    // （上一句/下一句/播放暂停…）全部失灵，直到用户随便点一下画面触发
    // [FocusReclaimCause.gesture] 才恢复——正是用户报的「必须先按一下暂停才能
    // 正常上下句」。更糟的是这段窗口里手柄 B 没人消费，会被 Android 合成成 BACK
    // 直接退页（见 [_swallowUnboundGamepadBack]）。
    //
    // 快路径（load 返回即出画）不进本方法，其 contentReady 那次回收时 [Video] 已挂载、
    // 本就有效，行为不变。
    _focusOwnership.reclaimAfterFrame(FocusReclaimCause.contentReady);
    // BUG-839：慢路径就绪后触发「换集保持全屏」的重进全屏（仅 initialFullscreen 新页生效）。
    _scheduleInitialFullscreenIfNeeded();
  }

  /// 打开 / 重试的唯一入口（[initState] 与 [_retryLoad] 都 fire-and-forget 地调它）。
  ///
  /// 各已知失败点在 [_initVideo] 内部自己置失败态；这里兜住**未预期**的异常（读库行抛、
  /// 合集成员查询抛、着色器 / 脚本目录枚举抛……）：此前这里 `rethrow` 进无人 await 的
  /// future，页面既不进失败态也没有重试入口，只剩永久转圈（BUG-4980）。统一收口成失败态
  /// + 原因，并撤掉首开时登记、还没交给 [_controller] 的在途控制器（否则它一直活到退页）。
  Future<void> _init() async {
    // 本页的一程起播从这里开始（首开与失败后的重试都经这里）：上一程还在途的任务
    // 全部作废，本集状态换新。这一程沿调用链一路传到 [_applyLoad]，中途每个 await 之后
    // 问它自己还是不是当前（重试 / 重新关联文件晚到的上一次起播不会冒充新一程）。远端
    // 起播在 [_openRemoteEpisode] 里每集再开一程。上一程（重试前失败的那一程）没有
    // 要落的断点，只释放它的流。
    final VideoEpisodeSession session = _episodeSlot.open(
      _localEpisodeIdentity(_activeBookUid),
      exit: const VideoEpisodeExit.discard(),
      sameEpisode: true,
    );
    try {
      await _initVideo(session);
    } on Exception catch (error, stack) {
      debugPrint('[VideoFushiPage] init failed: $error\n$stack');
      ErrorLogService.instance.log('VideoFushi.init', error, stack);
      final VideoPlayerController? pending = _pendingController;
      if (pending != null && !identical(pending, _controller)) {
        pending.dispose();
      }
      _pendingController = null;
      // 先写字段再刷新：页面已卸载时也要让下面 finally 的收藏来源上报看到失败。
      _failed = true;
      _failureHealsOnOpen = false;
      _failReason = _describeLoadFailure(error);
      _failTorrentVideo = null;
      _missingResource = false;
      _missingRow = null;
      if (mounted) setState(() {});
    } finally {
      if (widget.initialRemoteFavorite != null &&
          (_failed || _missingResource)) {
        _reportRemoteFavoriteUnavailable(
          _missingResource
              ? FavoriteVideoOriginFailure.localFileMissing
              : FavoriteVideoOriginFailure.playbackFailed,
        );
      }
    }
  }

  Future<void> _initVideo(VideoEpisodeSession session) async {
    // TODO-1063: 视频毕业为常驻媒体类型后，配置方案的「媒体类型绑定」也支持
    // 绑定 profile 到 'video'。打开视频即解析并应用绑定的 profile（与阅读器
    // /有声书同构），使看视频时的查词浮层 / 制卡按绑定 profile 生效。与视频
    // 加载并行、失败非致命（unawaited + 内部 try/catch）。
    unawaited(_resolveAndApplyVideoProfile());
    // 挑字幕 / 音轨的目标语言在加载途中就要用，先读好。
    await _loadWorkContentLanguages();
    if (!mounted || !session.isCurrent) return;
    switch (_backend) {
      case RemoteDiscVideoPlaybackBackend(:final RemoteDiscMenuSource disc):
        await _initRemoteDisc(session, disc);
        return;
      case RemoteVideoPlaybackBackend remote:
        if (!session.isCurrent) return;
        await _initRemote(remote);
        return;
      case LocalVideoPlaybackBackend() || WebVideoPlaybackBackend():
        break;
    }
    final WebVideoSite? site = widget.webSite;
    final VideoBookRow? row = site != null
        ? webVideoSiteRow(site)
        : await widget.repo.getByBookUid(_activeBookUid);
    if (!session.isCurrent) return;
    if (row == null) {
      if (mounted) {
        setState(() {
          _failed = true;
          _failReason = t.video_load_failed_not_found;
        });
      }
      return;
    }
    _bookRow = row;

    // TODO-1157：书架里「粘贴 URL 导入」的流媒体书（videoPath 是 http/https）不走本地
    // 文件加载路径，而是按 videoPath/streamSpecJson 重建流客户端，复用与「导入即播」一致
    // 的远端播放路径（_initRemote）。YouTube 会在 buildStreamVideoLaunch 里重解析（临时流
    // URL 会过期）；重建失败按打开失败处理。放在读 row 后、本地字幕/进度恢复前短路。
    if (isStreamVideoBook(row)) {
      // BUG-3490：卡片片段回看在线条目直接在线播放，不再要求先下载。取流（URL /
      // YouTube 经 youtube_explode、在线视频源经扩展 getVideoList）不改任何进度；
      // 本地进度、观看统计与远端上报在回看态各自被拦下。网页播放器（站点自己的
      // 播放器，会记进站点观看记录）在回看中不进，见下方分流。
      // 在线视频源（Aniyomi）入库集：按行里的规格重建扩展 client（起播时向扩展
      // 取流），合集里同一作品的在线行作连播成员。
      if (isAnimeSourceVideoPath(
        rootRegistry.tryResolveNullable(row.videoPath),
      )) {
        _setLoadingPhase(_VideoLoadPhase.connecting);
        final RemoteVideoPlaybackBackend remote;
        try {
          // 合规门 + 运行时平台门（iOS 不带在线源宿主、没有 Mihon 宿主的平台）：
          // 取 animeMihonManager 之前先问门——门外取用会在不该有宿主的平台上起宿主
          // （或直接抛 UnsupportedError）。不可用走下面「扩展不可用」的失败提示。
          if (!OnlineSourceKind.anime.isAvailable) {
            throw const AnimeSourceLaunchUnavailable(
              'online video sources are unavailable on this platform',
            );
          }
          final AnimeSourceReopen launch = await mihonFeature.required
              .reopenAnimeBook(
                row: row,
                database: appModel.database,
                repository: widget.repo,
                host: appModel.onlineSourcesHost.animeMihonManager,
                playlistCollectionId: widget.playlistCollectionId,
                subtitleLanguage: () => resolveSubtitleDownloadLanguage(
                  explicitSubtitlePreference:
                      appModel.prefsRepo.jimakuDefaultLanguage,
                  globalDefaultContentLanguage: appModel.defaultContentLanguage,
                ),
              );
          if (!mounted) {
            closeOwnedRemoteVideoClient(launch.client);
            return;
          }
          remote = RemoteVideoPlaybackBackend(
            launchInfo: launch.info,
            client: launch.client,
            ownsClient: true,
            handedOver: false,
            members: launch.members,
            launchStartIndex: launch.startIndex,
          );
          _installDriver(_RemoteStreamPlayerDriver(this, remote));
        } catch (e) {
          debugPrint('[VideoFushiPage] anime-source launch failed: $e');
          if (mounted) {
            setState(() {
              _failed = true;
              _failReason = e is AnimeSourceLaunchUnavailable
                  ? t.video_online_extension_unavailable
                  : _describeLoadFailure(e);
            });
          }
          return;
        }
        if (!session.isCurrent) return;
        await _initRemote(remote);
        return;
      }
      // 媒体服务器入库条目：按行里的服务器身份找设置里同一台服务器现建客户端
      // （流地址带令牌、换线路就变，不落库），合集里同一部剧的入库行作连播成员。
      if (isMediaServerVideoPath(
        rootRegistry.tryResolveNullable(row.videoPath),
      )) {
        _setLoadingPhase(_VideoLoadPhase.connecting);
        // 当前线路不通时由客户端的请求漏斗自动换线路（MediaServerRouteFailover），
        // 这里不用管。
        final SyncRepository syncRepo = SyncRepository(appModel.database);
        final RemoteVideoPlaybackBackend remote;
        try {
          final launch = await buildMediaServerLaunch(
            row: row,
            database: appModel.database,
            repository: widget.repo,
            loadConfigs: syncRepo.getMediaServers,
            playlistCollectionId: widget.playlistCollectionId,
          );
          if (!mounted) {
            // 页面在协商途中已关：这只现建的客户端没人会再用（BUG-5012）。
            closeOwnedRemoteVideoClient(launch.client);
            return;
          }
          remote = RemoteVideoPlaybackBackend(
            launchInfo: launch.info,
            client: launch.client,
            ownsClient: true,
            handedOver: false,
            members: launch.members,
            localMembers: launch.localMembers,
            launchStartIndex: launch.startIndex,
          );
          _installDriver(_RemoteStreamPlayerDriver(this, remote));
        } catch (e) {
          debugPrint('[VideoFushiPage] media-server launch failed: $e');
          if (mounted) {
            setState(() {
              _failed = true;
              _failReason = e is MediaServerLaunchUnavailable
                  ? t.video_media_server_launch_unavailable
                  : _describeLoadFailure(e);
            });
          }
          return;
        }
        if (!session.isCurrent) return;
        await _initRemote(remote);
        return;
      }
      // 有列表上下文的流媒体书（合集里的流媒体书 / 从 YouTube 播放列表打开）：选集面板
      // 列出整份列表，每集一本书、换集换页（拍板台 zGXhhMAglH）。网页档 / 内置网页播放器 /
      // 内核播放三条路都用这同一份列表，所以在分流之前建。
      _liveChannel = isLiveIptvBook(row);
      await _loadStreamBookEpisodes();
      if (!mounted || !session.isCurrent) return;
      // 网页视频站（Netflix / YouTube 页 / TVer……）在 Windows 上由站点自己的播放器播：
      // 引擎能做底层合成时**就在本页**播（站点画面垫在原生控件下面，控件 / 字幕 / 查词
      // 与本地视频同一套），否则交给内置网页播放器页。在这里分流而非各 push 点：书架 /
      // 首页 / 合集 / 作品页 / app 外打开 8 处入口全部自动覆盖。见 web_source.part.dart。
      if (!_sourceReviewActive &&
          shouldOpenInWebVideoPlayer(
            rootRegistry.localPathOrEmpty(row.videoPath),
          )) {
        if (!session.isCurrent) return;
        final _WebVideoPlaybackController web = _WebVideoPlaybackController(
          this,
        );
        _pendingDriver = web;
        await web.open(row);
        return;
      }
      // TODO-1307：把「正在连接视频流…」阶段反馈提前到 buildStreamVideoLaunch（YouTube 快
      // 解析 getManifest 有网络往返、慢网仍可数秒）之前，避免解析期页面裸转圈「点了没动静」。
      _setLoadingPhase(_VideoLoadPhase.connecting);
      // 来源直链解析器（AList 登录态 / SFTP 的 SSH 连接）交给客户端后由客户端关；
      // 交出去之前失败、或客户端没收下它，都在这里关（BUG-5012）。
      StreamUrlResolver? sourceUrlResolver;
      final RemoteVideoPlaybackBackend remote;
      try {
        // `.strm` 流指针：videoPath 是 `.strm` 自身（本地或来源根内的网络条目），
        // 起播时现读出它指向的流地址，之后整条链路按**目标地址**走——认证头
        // 只用于读 `.strm` 本身（它在来源根内），目标多为第三方主机，下面按目标
        // 地址重新解析、自然拿不到来源凭据。
        VideoBookRow launchRow = row;
        if (isStrmPath(rootRegistry.localPathOrEmpty(row.videoPath))) {
          final StreamUrlResolver? strmResolver =
              await resolveSourceStreamUrlResolver(
                db: appModel.database,
                sourceId: row.sourceId,
              );
          try {
            final String strmTarget = await resolveStrmStreamTarget(
              rootRegistry.localPathOrEmpty(row.videoPath),
              strmHttpHeaders: await resolveSourceStreamHeaders(
                db: appModel.database,
                sourceId: row.sourceId,
                targetUrl: rootRegistry.localPathOrEmpty(row.videoPath),
              ),
              urlResolver: strmResolver,
            );
            launchRow = row.copyWith(
              videoPath: Value<StoredPath?>(rootRegistry.toStored(strmTarget)),
            );
          } finally {
            strmResolver?.close();
          }
        }
        // 来源库网络视频（WebDAV）：认证头按 sourceId 现解析（凭据不落行级
        // spec——改来源密码一处生效）；非来源书解析为空 map，零分支。
        // targetUrl 传本行真实流地址：来源根下的 m3u8 清单可以指向第三方主机，
        // 那些行同样带本来源的 sourceId，不按目标地址收口就会把 NAS 账号密码
        // 发给第三方（见 source_library/stream_auth_scope.dart）。
        final Map<String, String> sourceHeaders =
            await resolveSourceStreamHeaders(
              db: appModel.database,
              sourceId: row.sourceId,
              targetUrl: rootRegistry.localPathOrEmpty(launchRow.videoPath),
            );
        // AList / OpenList 来源：条目地址不能直接播，起播前经 fs/get 换临期签名
        // 直链；非该来源解析为 null，零分支。
        sourceUrlResolver = await resolveSourceStreamUrlResolver(
          db: appModel.database,
          sourceId: row.sourceId,
        );
        final ({UrlStreamVideoClient client, RemoteVideoInfo info}) launch =
            await buildStreamVideoLaunch(
              launchRow,
              youtubeTargetHeight: appModel.youtubeQualityTargetHeightOrNull,
              sourceHttpHeaders: sourceHeaders,
              sourceUrlResolver: sourceUrlResolver,
            );
        if (!identical(launch.client.urlResolver, sourceUrlResolver)) {
          sourceUrlResolver?.close();
        }
        sourceUrlResolver = null; // 已归客户端（或已关）。
        if (!mounted) {
          launch.client.close();
          return;
        }
        remote = RemoteVideoPlaybackBackend(
          launchInfo: launch.info,
          client: launch.client,
          ownsClient: true,
          handedOver: false,
        );
        _installDriver(_RemoteStreamPlayerDriver(this, remote));
      } on Exception catch (e, stack) {
        sourceUrlResolver?.close();
        debugPrint('[VideoFushiPage] stream book launch build failed: $e');
        // 失败原因必须进错误日志：页面上只有一句归类后的文案，YouTube 兜底链逐 client
        // 的原因（超时 / unplayable / 403）只在异常本身里。
        ErrorLogService.instance.log('VideoFushi.streamLaunch', e, stack);
        _markLiveChannelUnavailable();
        if (mounted) {
          setState(() {
            _failed = true;
            _failReason = _describeLoadFailure(e);
          });
        }
        return;
      }
      if (!session.isCurrent) return;
      await _initRemote(remote);
      return;
    }

    // 记录持久化的字幕源（菜单高亮当前项用）+ 音轨偏好（换集复用）+ 音画延迟
    // （跨重启保留）+ 播放倍速（per-book 偏好，速度记忆）。
    // 播放器的选择状态是本机文本形态；本机解析不了的字幕文件 = 没有可加载的字幕。
    _currentSubtitleSource = localSubtitleSourceText(row.subtitleSource);
    // 副字幕源 / 音轨 / 两条调轴是逐条播放设置（`video_playback_settings`，v183 F5b）。
    final VideoPlaybackSettingsRow? playbackRow = await _playbackSettings.row(
      row.bookUid,
    );
    if (!mounted) return;
    _currentSecondarySubtitleSource = localSubtitleSourceText(
      playbackRow?.secondarySubtitle,
    );
    _currentAudioTrackId = playbackRow?.audioTrackId;
    // 下面按持久化值重设 _delayMs：先作废「对齐产物 → 调轴归零」的旧结论与在途检查，
    // 由 _applyLoad 按本次实际选中的字幕档重算（否则在途检查可能在系列级调轴赋值
    // 之前回来，把系列值当成生效值留下）。
    _primarySubtitleAligned = false;
    _episodeSlot.cancelTask(VideoEpisodeTaskKind.subtitleAlignmentCheck);
    _delayMs = playbackRow?.delayMs ?? 0;
    // TODO-2837：副字幕独立调轴（null = 跟随主字幕）。
    _secondaryDelayMs = playbackRow?.secondaryDelayMs;
    await _restorePagePlaybackPreferences();

    // 统一合集 Phase 3：本集若作为某 playlist 合集的一集打开（widget.playlistCollectionId
    // 非空），从合集成员建兄弟集列表（剧集面板 / 上下集 / 连播上下文）。每集是独立
    // VideoBooks 行，当前集照单视频路径加载（_activeBookUid 恒为当前集）。
    final int? collectionId = widget.playlistCollectionId;
    if (collectionId != null) {
      // video-5：合集行、成员、集行、集级刮削一次批量取齐（语句数与集数无关），
      // 不再在首帧前逐集各查两次。
      final CollectionPlaybackSnapshot snapshot = await widget.repo
          .collectionPlaybackSnapshot(collectionId);
      if (!session.isCurrent) return;
      final MediaCollectionRow? col = snapshot.collection;
      // 同系列音轨/调轴记忆（schema v52）：系列（合集）级偏好优先，回退本集 per-book
      // 值（兼容统一合集迁移前已存的各集值，Never break userspace）。合集内任一集
      // 选音轨/调轴即写系列级，其余集加载时（含从书架直接进某集）共享同一值 —— 恢复
      // 统一合集迁移前「多集共享一行 → 整片一个音轨/一个调轴」的行为。
      _currentAudioTrackId = effectiveSeriesAudioTrackId(
        col?.audioTrackId,
        playbackRow?.audioTrackId,
      );
      _delayMs = effectiveSeriesDelayMs(
        col?.subtitleDelayMs,
        playbackRow?.delayMs ?? 0,
      );
      // TODO-2837：副轨调轴同款系列级优先（两层都 null = 跟随主字幕）。
      _secondaryDelayMs = effectiveSeriesSecondaryDelayMs(
        col?.secondarySubtitleDelayMs,
        playbackRow?.secondaryDelayMs,
      );
      // v68 Jellyfin 对齐：剧集面板要 ①集级刮削集名 ②合集横图回退链 ③看完/在看
      // 角标。作品名作集名判据（集名缺失时集级刮削会把作品名回填进 title，那不是
      // 集名——与合集详情页 `_scrapedEpisodeTitle` 同判据）。
      _playlistCollectionImages = snapshot.images;
      _siblingSubtitleChoice = pickLatestSiblingSubtitleChoice(
        snapshot.episodes,
        currentBookUid: _activeBookUid,
      );
      final List<_PlaylistEpisodeRef> refs = _collectionEpisodeRefs(snapshot);
      _episodes = refs;
      // 选集面板的剧照与封面来源后台读，不挡首帧（拍板
      // design-player-episode-rail-stills）。
      unawaited(_loadPlaylistEpisodeThumbSources(refs));
      final int idx = refs.indexWhere(
        (_PlaylistEpisodeRef e) => e.bookUid == _activeBookUid,
      );
      _currentEpisode = idx >= 0 ? idx : 0;
      if (refs.length > 1) {
        // TODO-761（方案 B）：记系列名（合集名），制卡 documentTitle 据此拼「系列名 - 剧集名」。
        _playlistTitle = col?.name;
      }
    }

    // 当前集照单视频加载（每集是独立 VideoBooks 行；_loadSingle 已尊重
    // widget.initialCueStartMs 与该行 lastPositionMs 续播）。
    if (widget.openBlurayMenu) {
      final _DiscMenuRuntimeCheck? runtime = await _ensureDiscMenuRuntime(
        rootRegistry.localPathOrEmpty(row.videoPath),
      );
      if (runtime == null || !mounted || !session.isCurrent) return;
      _currentSubtitleSource = null;
      _currentSecondarySubtitleSource = null;
      _currentAudioTrackId = null;
      _delayMs = 0;
      _secondaryDelayMs = null;
      await _applyLoad(
        session: session,
        restores: session.restoreTracks(),
        videoPath: rootRegistry.tryResolveNullable(row.videoPath),
        cues: const <AudioCue>[],
        title: row.title,
        initialPositionMs: 0,
        startIntent: EpisodeStartIntent.initialOpen,
        verifiedBlurayJavaHome: runtime.javaHome,
      );
      return;
    }
    await _loadSingle(row, session);
  }

  /// 流式原盘会话：没有本机库行，用一条只作身份的伪行走原盘会话的同一条加载路径
  /// （BD-J 运行时检查、开盘、会话外壳），设备串交给 libmpv。
  Future<void> _initRemoteDisc(
    VideoEpisodeSession session,
    RemoteDiscMenuSource source,
  ) async {
    _bookRow = VideoBookRow(
      bookUid: widget.bookUid,
      title: source.title,
      videoPath: rootRegistry.toStored(source.representativeMemberPath),
      lastPositionMs: 0,
      currentEpisode: 0,
    );
    String? verifiedJavaHome;
    if (!source.isDvd) {
      final BlurayMenuInfo? info;
      try {
        info = await source.readMenuInfo();
      } catch (error, stack) {
        ErrorLogService.instance.log('VideoDiscMenu.remoteIndex', error, stack);
        if (mounted && session.isCurrent) {
          setState(() {
            _failed = true;
            _failReason = t.video_disc_navigation_failed;
          });
        }
        return;
      }
      final _DiscMenuRuntimeCheck? runtime = await _ensureDiscMenuRuntimeFor(
        info,
      );
      if (runtime == null) return;
      verifiedJavaHome = runtime.javaHome;
    }
    if (!mounted || !session.isCurrent) return;
    _currentSubtitleSource = null;
    _currentSecondarySubtitleSource = null;
    _currentAudioTrackId = null;
    _delayMs = 0;
    _secondaryDelayMs = null;
    await _restorePagePlaybackPreferences();
    if (!mounted || !session.isCurrent) return;
    await _applyLoad(
      session: session,
      restores: session.restoreTracks(),
      videoPath: null,
      mediaUri: source.nativeDevice,
      cues: const <AudioCue>[],
      title: source.title,
      initialPositionMs: 0,
      startIntent: EpisodeStartIntent.initialOpen,
      verifiedBlurayJavaHome: verifiedJavaHome,
    );
  }

  Future<void> _initRemote(RemoteVideoPlaybackBackend remote) async {
    // 客户端合集连播：有序成员列表（>1 才成合集）在后端上。起播成员 = 首页点的那个
    // （widget.remoteInfo，其下标 = initialEpisodeIndex）。
    remote.resetActiveMember();
    final RemoteVideoInfo info = remote.info;
    // BUG-3332：远端 / 在线视频的作品名（合集名）进同一个槽位，制卡的作品名标签与
    // 「系列名 - 剧集名」documentTitle 才有作品名；此前远端恒 null，扩展在线看的卡只剩
    // 「Episode 2」这种几乎无用的标签。流媒体书合集没有远端作品名，用合集名。
    _playlistTitle = remoteVideoWorkTitle(info) ?? _streamBookSeriesTitle;
    _currentSubtitleSource = null;
    _currentSecondarySubtitleSource = null;
    // 远端音轨恢复（BUG-1636 → 播放偏好同步泛化批）：本地带戳选择与 host 下发值
    // 逐字段 LWW；都无 = null 跟随 libmpv 默认轨。_applyLoad 里 _restoreAudioTrack
    // 会按它选轨。
    _currentAudioTrackId = await _resolveRemoteInitialAudioTrackId(
      info,
      _activeBookUid,
    );
    // BUG-996：远端播放跟随 host 下发的字幕时序偏移（此前恒 0，字幕调轴不同步）。
    // 通道已就绪——_applyLoad 里 controller.setDelayMs(_delayMs) 会应用它。
    // 互联远端调轴不持久化 bug：host 值与本地 prefs 经 LWW 取严格较新者——本机调过
    // 的轴退出重进不再被 host 的 0 覆盖。
    _delayMs = await _resolveRemoteInitialDelayMs(info, _activeBookUid);
    // TODO-2837 远端副字幕支持：先置中性值，真实来源/调轴在 [_loadRemoteEpisode]
    // 按 (uid, ep) 从本地 prefs 恢复（副字幕轨是本机自选的，host 不参与同步）。
    _secondaryDelayMs = null;
    await _restorePagePlaybackPreferences();

    // 客户端合集连播（Phase 3 合集 = N 个独立 VideoBooks 行）：host 不把兄弟集填进
    // RemoteVideoInfo.episodes（那是旧单行 playlistJson 模型），故由 client 用合集成员列表
    // 建 _episodes，绕开 info.isPlaylist 门控。换集换的是成员 id（见 _loadRemoteEpisode）。
    if (remote.isCollection) {
      final List<RemoteVideoInfo> members = remote.members;
      // 媒体库在线合集（在线视频源剧集）：来源链接的 uid 就是该集的行，起播成员已由
      // 它定位（remote.launchStartIndex）；链接里的 episodeIndex 恒 0，不能盖掉
      // （BUG-3490）。
      final int startIndex =
          ((remote.launchStartIndex == null
                      ? widget.sourceReview?.episodeIndex
                      : null) ??
                  _remoteLastAttemptedEpisode ??
                  widget.initialEpisodeIndex ??
                  remote.launchStartIndex ??
                  0)
              .clamp(0, members.length - 1);
      _episodes = <_PlaylistEpisodeRef>[
        for (final RemoteVideoInfo m in members)
          // 远端合集成员自带封面（host 下发 coverUrl + 稳定 id 作缓存键）——
          // 此前这里只取 title，剧集列表因此对远端也恒无图。
          _PlaylistEpisodeRef(
            title: m.title,
            localCoverUid: remote.localMembers[m.id]?.bookUid,
            coverPath: rootRegistry.tryResolveNullable(
              remote.localMembers[m.id]?.coverPath,
            ),
            positionMs:
                remote.localMembers[m.id]?.lastPositionMs ?? m.positionMs,
            coverUrl: m.coverUrl,
            coverCacheKey: m.id,
            // 剧集面板看完/在看角标（互联完整支持批次）：host 下发 completedAt +
            // 断点即口径，与本地集（completedAt / lastPositionMs）对齐。
            completed: m.completedAt != null,
            started: m.positionMs > 0,
            progress: (m.durationMs ?? 0) > 0 && m.positionMs > 0
                ? (m.positionMs / m.durationMs!).clamp(0.0, 1.0)
                : null,
            // 分栏与合集详情页同口径：host 下发的生效分栏（BUG-5084）。
            sectionKey: m.collectionGroupKey,
          ),
      ];
      if (remote.localMembers.isNotEmpty) {
        unawaited(_loadPlaylistEpisodeThumbSources(_episodes));
      }
      remote.activateMember(startIndex);
      _delayMs = await _resolveRemoteInitialDelayMs(
        members[startIndex],
        members[startIndex].id,
      );
      _currentAudioTrackId = await _resolveRemoteInitialAudioTrackId(
        members[startIndex],
        members[startIndex].id,
      );
      await _openRemoteEpisode(
        remote,
        startIndex,
        startIntent: widget.sourceReview == null
            ? widget.initialEpisodeIntent
            : EpisodeStartIntent.explicitCue,
        // 首开 / 重试：上一程（起播入口那一程，或失败的那一程）没有要落的断点。
        exit: const VideoEpisodeExit.discard(),
        sameEpisode: true,
        // 开播位置交给 [_loadRemoteStream] 定（互联走三方判定，否则 LWW）；只有卡片
        // 回看带显式起点。这里预先算会在三方判定之外多读一次 host（离线时多等一轮超时）。
        initialPositionMsOverride: widget.sourceReview?.startMs,
      );
      return;
    }

    // TODO-885: 远端播放列表（旧单行多集 playlistJson 模型）——把 host 下发的 episodes 映射成
    // _episodes（path 留空，切集靠 episodeIndex 向 host 重新建流），复用既有 _isPlaylist / 剧集
    // 面板 / 上下集。
    final int startIndex = info.isPlaylist
        ? (widget.sourceReview?.episodeIndex ??
                  widget.initialEpisodeIndex ??
                  info.currentEpisode.value)
              .clamp(0, info.episodes.length - 1)
        : 0;
    if (info.isPlaylist) {
      _episodes = <_PlaylistEpisodeRef>[
        for (final RemoteVideoEpisode ep in info.episodes)
          _PlaylistEpisodeRef(title: ep.title),
      ];
    }
    await _openRemoteEpisode(
      remote,
      startIndex,
      startIntent: widget.sourceReview == null
          ? widget.initialEpisodeIntent
          : EpisodeStartIntent.explicitCue,
      exit: const VideoEpisodeExit.discard(),
      sameEpisode: true,
      // 起播集恢复其按集断点：由 [_loadRemoteStream] 定（同上，只有卡片回看带显式起点）。
      initialPositionMsOverride: widget.sourceReview?.startMs,
    );
  }

  /// 远端换集 / 起播（TODO-885）：开播选集列表第 [index] 集的新一程。旧一程按 [exit]
  /// 用它自己的身份收尾（[VideoEpisodeSlot.open]：释放流 → 落断点 → 上报停止），再向
  /// 来源取流起播（[_loadRemoteStream]）。同一集重载走 [_reloadRemoteEpisode]，不经这里。
  /// [sameEpisode]：从起播入口 / 失败重试接过来的同一集（[VideoEpisodeSlot.open]）。
  Future<void> _openRemoteEpisode(
    RemoteVideoPlaybackBackend remote,
    int index, {
    required EpisodeStartIntent startIntent,
    required VideoEpisodeExit exit,
    int? initialPositionMsOverride,
    bool sameEpisode = false,
  }) async {
    final EpisodeIdentity identity = remote.episodeIdentity(
      index,
      bookUid: _activeBookUid,
      streamBookEpisodes: _streamBookEpisodes,
    );
    final RemoteVideoInfo info = remote.infoFor(identity);
    // 合集连播模式：换集换的是**兄弟成员 id**（各自独立单视频，host 集序号恒 0），并把
    // 当前成员指针切到目标成员，使后端的当前条目 / 断点键 / 字幕键 / host 上报跟随。
    // host-playlist / 单视频模式：同一 info.id 换 host 集序号（旧行为，零变化）。
    remote.activateMember(identity.listIndex);
    _remoteLastAttemptedEpisode = index;
    final VideoEpisodeSession session = _episodeSlot.open(
      identity,
      exit: exit,
      sameEpisode: sameEpisode,
    );
    // 起播恢复的身份与这一集同一刻定下：下面每个 await 期间用户都可能已改选 / 关掉。
    final VideoTrackRestores restores = session.restoreTracks();
    if (_controller != null) session.state.beginStreamSwap();
    // 逐条播放设置在表里（`video_playback_settings`，读是异步的）：先开这一程再读，读回
    // 来时这一程已被更晚的换集取代就整份丢弃——快速连切时较早那集的设置晚回来，不会盖到
    // 当前集上。
    // 合集连播：调轴 / 音轨按成员 id 与 host 下发值逐字段 LWW；host-playlist / 单视频
    // 换集复用同一值。
    final int? delayMs = remote.isCollection
        ? await _resolveRemoteInitialDelayMs(info, info.id)
        : null;
    final String? audioTrackId = remote.isCollection
        ? await _resolveRemoteInitialAudioTrackId(info, info.id)
        : null;
    // TODO-2837 远端副字幕（播放偏好同步泛化批）：来源与独立调轴按 uid 做本地带戳
    // 值 vs host 下发值的逐字段 LWW。_applyLoad 内 setSecondaryDelayMs 应用调轴、
    // _restoreSecondarySubtitle 远端分支重放来源。同一集重载不重算（用户这一集里改过
    // 的副字幕照旧）。
    final String secUid = identity.progressKey.uid;
    final String? secondarySource = await _resolveRemoteInitialSecondarySource(
      info,
      secUid,
    );
    final int? secondaryDelayMs = await _resolveRemoteInitialSecondaryDelayMs(
      info,
      secUid,
    );
    if (!mounted || !session.isCurrent) return;
    if (remote.isCollection) {
      _delayMs = delayMs!;
      if (restores.audio.isCurrent) _currentAudioTrackId = audioTrackId;
    }
    if (!restores.secondary.yieldsToUser) {
      // 用户已开工还没占槽：上一集的选择也不再算数。
      _currentSecondarySubtitleSource = restores.secondary.isCurrent
          ? secondarySource
          : null;
    }
    _secondaryDelayMs = secondaryDelayMs;
    await _loadRemoteStream(
      remote,
      session,
      restores: restores,
      startIntent: startIntent,
      initialPositionMsOverride: initialPositionMsOverride,
    );
  }

  /// 在 [seq] 这一程里向来源取流、下字幕、起播（换集与同一集重载共用），复用
  /// [_applyLoad]。慢路径（下字幕）期间这一程被取代就放弃应用。这一程的本集状态只经
  /// `seq.state` 读写。
  ///
  /// [silentRecovery] 为 true 时用于同一集断流兜底热恢复：不亮居中换集遮罩、复用
  /// 当前已加载的字幕（免重复下载/解析）、保留页面焦点与弹幕等状态，尽量无感续播。
  ///
  /// [restores] 是这次载入的起播恢复票（换集时与这一集同一刻领）；同一集带遮罩的重载不给，
  /// 在这里领；无感热恢复不恢复字幕，用不到。
  Future<void> _loadRemoteStream(
    RemoteVideoPlaybackBackend remote,
    VideoEpisodeSession seq, {
    VideoTrackRestores? restores,
    required EpisodeStartIntent startIntent,
    int? initialPositionMsOverride,
    bool silentRecovery = false,
  }) async {
    final EpisodeIdentity identity = seq.identity;
    final int index = identity.listIndex;
    final HostEpisodeIndex streamEpisodeIndex =
        identity.hostEpisodeIndex ?? HostEpisodeIndex.single;
    final RemoteVideoInfo info = remote.infoFor(identity);
    // 跨来源合集：这一集按它自己的来源取流（[RemoteVideoPlaybackBackend.clientFor]）。
    final RemoteVideoClient client = remote.clientFor(identity);
    // 远端画质档（媒体服务器 / 互联）：起播协商前把用户偏好写进 client（client 本身
    // 不读偏好）。两边的偏好键分开，见 [_readQualityPresetIndex]。
    final Object qualityClient = client;
    if (qualityClient is RemoteVideoQualityLimit) {
      qualityClient.qualityPresetIndex = _readQualityPresetIndex(qualityClient);
    }
    // 这一程向来源开的那条流：停止上报 / 释放 / 暂停上报的基线都挂在它上面。
    final RemotePlaybackInstance playback = seq.beginRemotePlayback(
      info: info,
      client: client,
    );
    final VideoPlayerController? existingController = _controller;
    final bool reuseCurrentSubtitles =
        silentRecovery && existingController != null;
    final VideoTrackRestores? restoring = reuseCurrentSubtitles
        ? null
        : restores ?? seq.restoreTracks();
    // BUG-3490：卡片片段回看直接串流，不再要求先下载。协商流地址本身（互联
    // `/streamurl`、Jellyfin / Emby `PlaybackInfo`、Plex part URL）不改服务器进度；
    // 会改进度的起播 / 心跳 / 暂停 / 停止上报全部经 [_remoteReportGate]，回看中一律
    // 不发。身份由 host 的 bookUid 担保（见 card_source_router 的远端分支）。
    // 换集 / 重载：旧流的整轨转文字作废，见 [_applyLoad]。断流热恢复同样换了一程，任务
    // 结果已注定丢弃，不取消就只剩 ffmpeg 在后台把旧流读完、入口锁着。
    _cancelGraphicSubtitleOcr();
    // 换集（页上已有在播的 controller）才亮换集 OSD；首开走页级加载态；静默断流热恢复
    // 不遮挡画面。
    final bool switching = _controller != null && !silentRecovery;
    if (switching) _remoteSwitchPhase.value = _VideoLoadPhase.connecting;
    // 整程一个 try：取流之前的本机字幕档重建 / 开播位置判定也会抛（读 prefs、问 host），
    // 换集 / 换档的调用方都是 fire-and-forget，漏在 try 外就成了未处理异常、页面卡在
    // 换集 OSD 上（BUG-4997）。失败态只归最新那一程，见 catch。
    try {
      // 新一程的本集状态是全新的（[VideoEpisodeSlot.open]）：「用户已关字幕」标记
      // （TODO-1307）、后端默认字幕 / host 外挂字幕、YouTube 画质档都从初值起。
      // BUG-1861：导入 / 下载的字幕档按集作用域——上一集下的档案不该挂在新集的列表里。
      // Xt3RCTPKhX：远端没有本地视频文件可枚举，所以本机档按集持久化
      // （[PreferencesRepository.remoteSubtitleFiles]），换集 / 重进时从那里**重建**本集的
      // 列表，而不是清空了事（此前切走再切回、或退出重进，之前下的字幕全部从列表消失，
      // 再下一次就落成带 (x) 序号的副本）。后端默认字幕也按集重新下发，先清掉上一集的。
      // 本地换源在 [_applyLoad] 的 `clipExportSourceChanged` 分支清（远端
      // `_currentVideoPath` 恒 null，走不到那里）。
      // 先查完再按集序号落：重建要逐个 `File.exists`，快速连切时较早那集的查询可能晚于
      // 后一集回来——直接 `= await` 会让作废的那一程把它那集的档覆盖到当前集列表上。
      if (!reuseCurrentSubtitles) {
        final List<SubtitleSource> restoredLocalSubtitles = await _subtitleStore
            .restoreLocalFiles(identity.progressKey);
        if (!seq.isCurrent || !mounted) return;
        seq.state.importedSubtitleSources = restoredLocalSubtitles;
      }
      // TODO-1213：先置「正在连接视频流…」（远端流须先向 host / 源建流，有网络往返）。
      _setLoadingPhase(_VideoLoadPhase.connecting);
      // BUG-4436：互联 host 的当前集 / 单视频 / 合集成员（sweep 同步的那个键）每一集载入
      // 时都与 sweep 走同一份三方判定定开播位置（冲突时从本机位置起播、上报 held 到裁决）。
      // 判定读 host 失败（离线 / 换了 host）才算回退值：本机库断点与清单取较新，不再问
      // host——判定刚读过一次失败，回退再问只会多等一轮超时。显式起点（换画质 / 换线路
      // 回到当前位置、卡片回看）照用调用方给的位置；回看中不碰服务器进度（BUG-3490）。
      //
      // 其余（非互联 / host-playlist 非首集）：首开与换集 / 连播（无 override）同一条
      // 判定，本机库断点、清单条目、互联 host 此刻的断点取较新（BUG-4304）。只读本机
      // 断点会让合集下一成员 / 播放列表下一集从本机旧断点起播，随后的实时上报（戳 =
      // now）把旧位置写回 host。
      //
      // 取流与开播位置互不依赖（取流请求不带起点，位置在 [_applyLoad] 才交给播放器），
      // 两条一起发（路线图 #3722 m3 gap-remote-4）：串行时 host 离线要先等位置读超时
      // （未选路 2 s 探测 / 已选路 15 s 请求上限）、再等取流同样一轮，实测 4.0 s / 17.0 s；
      // 并行后是 2.0 s / 15.0 s。位置这条先失败（抛出）时取流的错误不能变成无人接的
      // 异步错误，先挂一个空的错误监听；后面 `await urlsFuture` 照样把错误抛给下面的
      // catch。本程被换集作废时不再等取流：换集路径已按 id 释放这次播放会话，晚到的
      // 流票由来源收到即释放（BUG-4461）。
      final Future<RemoteVideoStreamUrls> urlsFuture = client
          .remoteVideoStreamUrls(info.id, episodeIndex: streamEpisodeIndex);
      unawaited(urlsFuture.then<void>((_) {}, onError: (Object _) {}));
      final EpisodeProgressKey startKey = identity.progressKey;
      final InterconnectSyncBackend? startHost =
          remoteEpisodeStartUsesThreeWay(
            episodeIndex: startKey.episodeIndex,
            intent: startIntent,
            sourceReviewActive: _sourceReviewActive,
          )
          ? interconnectHostOf(client)
          : null;
      // 直播没有「上次看到哪」：任何断点都落在直播窗口之外。
      final int initialPositionMs = _liveChannel
          ? 0
          : startHost != null
          ? await _remoteSessionFor(startHost).startPositionFor(
              startKey.uid,
              fallback: () async =>
                  initialPositionMsOverride ??
                  await _resolveRemoteInitialPositionMs(
                    client,
                    info,
                    identity,
                    askHost: false,
                  ),
            )
          : initialPositionMsOverride ??
                await _resolveRemoteInitialPositionMs(client, info, identity);
      if (!seq.isCurrent || !mounted) return;
      final RemoteVideoStreamUrls urls = await urlsFuture;
      // 等取流期间这一程被换集 / 重载取代：结果不写进任何一程（晚到的流票由来源收到即
      // 释放，BUG-4461）。
      if (!seq.isCurrent || !mounted) return;
      seq.state.remoteEmbeddedSubtitleTracks = urls.embeddedSubtitleTracks;
      // host 不支持按名下载时列表留空：列了也选不了。
      seq.state.remoteSidecarSubtitles =
          client is RemoteVideoSidecarSubtitleFetch
          ? urls.sidecarSubtitles
          : const <RemoteVideoSidecarSubtitle>[];
      seq.state.remoteStreamIsOriginalContainer =
          urls.streamIsOriginalContainer;
      seq.state.remoteSourceRequiresDolbyVisionReshape =
          urls.sourceRequiresDolbyVisionReshape;
      String? externalSub;
      List<AudioCue> cues = const <AudioCue>[];
      // 内嵌轨 / host 外挂重放成功时的持久化编码（`embedded:<n>` 等）：选择态写它而不是
      // 外挂文件路径（下载的临时抽取产物），否则字幕菜单的那一行高亮不上、再选一次还会
      // 重复下载。
      String? restoredPrimarySource;
      // BUG-2590：上次是服务器抽不出、走了 libmpv 回落的内嵌轨——起播后仍按同一
      // 序号交给 libmpv（mpv 轨表要等 load 后才有，故记下来在 _applyLoad 之后做）。
      RemoteVideoEmbeddedSubtitleTrack? playerRenderedTrack;
      // 用户给这一集记住的字幕选择（见 PreferencesRepository.remoteSubtitleSources）。合集
      // 连播下按成员 id 记忆（键 = (成员 id, 0)）；单视频 / host-playlist 沿用
      // (_activeBookUid, index)。
      final String? persistedSub = appModel.prefsRepo.remoteSubtitleSource(
        identity.progressKey.uid,
        episodeIndex: identity.progressKey.episodeIndex,
      );
      RemoteBackendDefaultSubtitlePlan backendDefaultPlan =
          RemoteBackendDefaultSubtitlePlan.none;
      if (reuseCurrentSubtitles) {
        // 同一集无感热恢复：字幕 cue 与选择态留在控制器和页面里不动，不再向服务器重复下载
        // / 抽取，也不在这里拍快照——恢复要好几秒，期间用户换 / 关字幕以他的为准。libmpv
        // 解码 / 绘制的轨在新流打开后按那一刻的选择重绑（[_rebindPlayerPrimarySubtitle]）。
      } else {
        // 优先恢复用户上次为该远端集手选的字幕：远端视频无本地 DB 行，字幕只进内存、退出即丢
        // （用户报「下载字幕没持久化退出影片就没了」的根因）。选择按 <bookUid>#ep 记忆在 prefs
        // （上面的 [persistedSub]），这里在落回 host 默认字幕之前重放。
        // BUG-5464：远端合集里这一成员自己没选过字幕时，按描述沿用兄弟成员最近一次的选择
        // （[_inheritedRemoteSubtitleSource]）——优先级：本成员自己的选择 > 沿用 > 下面的
        // 语言偏好 / 服务器默认。沿用来的编码与重放走同一条路径，但和起播默认挑选一样
        // **不持久化**（起播恢复一律不写记忆）。
        final String? inheritedSub = persistedSub == null && remote.isCollection
            ? await _inheritedRemoteSubtitleSource(
                info,
                remote: remote,
                embeddedTracks: seq.state.remoteEmbeddedSubtitleTracks,
                sidecars: seq.state.remoteSidecarSubtitles,
              )
            : null;
        if (!seq.isCurrent || !mounted) return;
        // 反馈 wCQIR4Pvz9：这一集没有持久化选择时，按「app 主字幕语言偏好 > 服务器默认
        // 标记（Jellyfin / Emby `IsDefault`）」挑一条轨起播；都不命中才落回下方后端默认
        // 外挂字幕。挑中的轨编码成 `embedded:<n>`，走下面与手选 / 重放同一条路径（服务器
        // 抽取、失败回落 libmpv 自绘）。只是本次默认、**不持久化**——改了偏好下次打开就按
        // 新偏好挑，用户在菜单里显式选择才记住。此前远端完全不看服务器默认标记，内嵌轨
        // 又只能手选，服务器标了默认的内嵌字幕起播从不显示。
        final List<String> subtitlePreferences =
            parseSubtitleLanguagePreferences(
              appModel.prefsRepo.videoSubtitlePreferredLanguages,
            );
        final RemoteVideoEmbeddedSubtitleTrack? startupTrack =
            persistedSub == null
            ? pickRemoteStartupSubtitleTrack(
                seq.state.remoteEmbeddedSubtitleTracks,
                preferences: subtitlePreferences,
                languageTag: _subtitleLanguageTag,
                audioLanguageTag: urls.defaultAudioLanguage ?? '',
              )
            : null;
        final String? startupSub =
            persistedSub ??
            inheritedSub ??
            (startupTrack == null
                ? null
                : SubtitleTrackEmbedded(startupTrack.streamIndex).persisted);
        final SubtitleTrackRef? startupRef = SubtitleTrackRef.parse(startupSub);
        bool subtitleResolved = false;
        if (startupSub != null) {
          if (startupRef is SubtitleTrackOff) {
            // 上次显式关闭 → 保持关闭，不加载 host 默认字幕（尊重用户选择）。
            subtitleResolved = true;
          } else if (startupRef is SubtitleTrackHostSidecar) {
            // 上次选的是互联 host 上的某一条外挂字幕（反馈 -CaVsioFhG）：按文件名
            // 重新下载。host 这一集已没有它 / 下载或解析失败 → 落回下方后端默认分支。
            final RemoteVideoSidecarSubtitle? sidecar =
                remoteHostSidecarForSource(
                  startupSub,
                  seq.state.remoteSidecarSubtitles,
                );
            if (sidecar != null) {
              _setLoadingPhase(_VideoLoadPhase.downloadingSubtitle);
              try {
                final File subtitle = await remote.subtitleSources
                    .downloadHostSidecar(sidecar, session: seq);
                cues = await _loadExternalSubtitleCues(subtitle.path, info.id);
                if (cues.isNotEmpty) {
                  externalSub = subtitle.path;
                  restoredPrimarySource = startupSub;
                  subtitleResolved = true;
                }
              } on Exception catch (e) {
                debugPrint(
                  '[VideoFushiPage] host sidecar subtitle replay failed: $e',
                );
              }
              if (!seq.isCurrent || !mounted) return;
            }
          } else if (startupRef is SubtitleTrackFile &&
              await _isRemoteLocalSubtitleFile(seq, startupSub)) {
            // 本机已下载 / 导入的字幕档（Jimaku / 手动导入落 video_subtitles/）→ 重放成
            // 「本机字幕」行的选中态（Xt3RCTPKhX：不再挂到后端默认字幕槽上）。旧版本只记了
            // 选择、没记档案列表：在这里补登记，让它有自己可删的行。上次选的若是后端默认
            // 字幕的临时档（不在本机字幕目录、也不在本集列表里），不走这里——落回下方
            // 后端默认分支重新下发，它仍是那条「服务端字幕」行。
            final bool exists =
                startupRef.hasParseableExtension &&
                await File(startupSub).exists();
            if (exists) {
              _setLoadingPhase(_VideoLoadPhase.downloadingSubtitle);
              cues = await _loadExternalSubtitleCues(startupSub, info.id);
            }
            if (!seq.isCurrent || !mounted) return;
            if (cues.isNotEmpty) {
              externalSub = startupSub;
              subtitleResolved = true;
              if (!seq.state.importedSubtitleSources.any(
                (SubtitleSource s) =>
                    sameExternalSubtitlePathForMenu(s, startupSub),
              )) {
                seq.state.importedSubtitleSources = <SubtitleSource>[
                  SubtitleSource.external(
                    externalPath: startupSub,
                    label: p.basename(startupSub),
                  ),
                  ...seq.state.importedSubtitleSources,
                ];
                _rememberLocalSubtitleFile(
                  identity.progressKey,
                  startupSub,
                  add: true,
                );
              }
            } else {
              // 重放失败不再静默：文件不在 / 格式认不出 / 解析出 0 条，各打一条日志
              // 并提示一次，然后照常落回后端默认字幕分支。
              debugPrint(
                '[VideoFushiPage] remote subtitle replay failed '
                'path=$startupSub exists=$exists cues=${cues.length}',
              );
              _showOsd(
                t.video_subtitle_restore_failed(label: p.basename(startupSub)),
                severity: ToastSeverity.warning,
              );
            }
          } else if (startupRef is SubtitleTrackEmbedded) {
            // 远端内嵌轨选择重放（互联完整支持批次）：此前 `embedded:<n>` 不重放、
            // 重进落回 host 默认字幕（选内嵌轨的用户每次进影片都要重选一遍）。向
            // host 重新抽取该轨（与 [_applyRemoteEmbeddedSubtitle] 同端点）；抽取
            // 失败（轨已变 / 旧 host）静默落回 host 默认分支，不阻断起播。
            final int streamIndex = startupRef.streamIndex;
            final RemoteVideoEmbeddedSubtitleTrack? track =
                _remoteEmbeddedTrackByStreamIndex(seq, streamIndex);
            if (track != null && !track.isText) {
              // 上次选的是图形轨：没有文字可下，起播后照旧交给 libmpv 自绘（时间表随选轨
              // 走边播边记 + 整轨来源）。流不是原始容器（转码 HLS 不带轨）就落回默认分支。
              if (urls.streamIsOriginalContainer && !track.isExternalFile) {
                playerRenderedTrack = track;
                subtitleResolved = true;
              }
            } else {
              _setLoadingPhase(_VideoLoadPhase.downloadingSubtitle);
              try {
                // 落地名与手选路径同源（轨自带的 fileName，扩展名随原格式）：
                // 此前写死 `.srt`，Emby 外挂 ASS 重进时被按 SRT 解析成空（BUG-3260）。
                final File subtitle = await remote.subtitleSources
                    .extractEmbeddedTrack(
                      identity,
                      streamIndex: streamIndex,
                      tag: '_emb$streamIndex',
                      fileName: track?.fileName,
                    );
                cues = await _loadExternalSubtitleCues(subtitle.path, info.id);
                if (cues.isNotEmpty) {
                  // 内嵌轨的临时抽取档由它自己的 `embedded:<n>` 行承载，不占后端默认
                  // 字幕槽（此前写进 [_episode.remoteSubtitlePath]，多出一条同内容的「服务端字幕」行）。
                  externalSub = subtitle.path;
                  restoredPrimarySource = startupSub;
                  subtitleResolved = true;
                } else if (track != null &&
                    track.isText &&
                    track.isExternalFile &&
                    (track.url?.isNotEmpty ?? false)) {
                  // BUG-3191：外挂字幕下到了却解析不出，起播后交给 libmpv 原格式读。
                  // 交的是**刚下好的本地文件**而不是轨的取流地址（BUG-3260）：下载可能是
                  // 回落到手拼端点才成功的，轨的 url 却是失效的 DeliveryUrl。
                  playerRenderedTrack = track.copyWith(url: subtitle.path);
                  subtitleResolved = true;
                }
              } on Exception catch (e) {
                debugPrint(
                  '[VideoFushiPage] embedded subtitle replay failed: $e',
                );
                // BUG-2590：服务器抽不出 → 与手选时同款回落，起播后交给 libmpv 解码（BUG-2648）；
                // 外挂文件轨走它自己的地址交给 libmpv（BUG-3191）。
                if (track != null &&
                    track.isText &&
                    (track.isExternalFile
                        ? (track.url?.isNotEmpty ?? false)
                        : urls.streamIsOriginalContainer)) {
                  playerRenderedTrack = track;
                  subtitleResolved = true;
                }
              }
            }
          }
          // host url / 文件已删 → 不在此解析，落回下方 host 默认分支。
        }
        // 反馈 1QkmT2vVTm：后端默认字幕「列不列」与「挂不挂」分开——有持久化选择时
        // 照样下载登记成菜单行（起播后再取，不拖慢起播），只是不挂到播放上。
        final bool hasPreresolvedCues =
            client is UrlStreamVideoClient && client.preresolvedCues.isNotEmpty;
        backendDefaultPlan = planRemoteBackendDefaultSubtitle(
          backendOffersDefault: urls.subtitleUrl != null,
          selectionRestored: subtitleResolved,
          hasPreresolvedCues: hasPreresolvedCues,
          languageAllowed: remoteFallbackSubtitleAllowedByLanguage(
            urls.fallbackSubtitleTrack,
            preferences: subtitlePreferences,
            languageTag: _subtitleLanguageTag,
            audioLanguageTag: urls.defaultAudioLanguage ?? '',
          ),
        );
        // TODO-1000：YouTube 等预解析好 cue（timedtext→AudioCue）时直接用，跳过
        // subtitleUrl 下载+解析（YouTube XML 字幕现有解析器不识别）。
        if (subtitleResolved) {
          // 已由持久化选择解析：跳过默认字幕分支。
        } else if (hasPreresolvedCues) {
          cues = client.preresolvedCues;
          // TODO-1302：登记 YouTube 字幕轨。预解析 cue 直接注入 overlay，但既不是 host
          // 外挂字幕（不写 _episode.remoteSubtitlePath）也不是内嵌轨枚举（_episode.remoteEmbeddedSubtitleTracks
          // 空），故远端字幕菜单原来渲染不出它、_currentSubtitleSource 留 null 让「关闭」被
          // 误显选中、用户选不回来。用非空合成源哨兵 [_kYoutubeCaptionsSource] 标识它，让菜单
          // 渲染并高亮「YouTube 字幕」行、「关闭」不再被误选。选择态由 _applyLoad 随恢复一起写；
          // 关闭走既有 _clearRemoteSubtitle（置 null）。
          restoredPrimarySource = _kYoutubeCaptionsSource;
        } else if (backendDefaultPlan ==
            RemoteBackendDefaultSubtitlePlan.apply) {
          // TODO-1213：进入「正在下载字幕…」阶段（host 若回调 onProgress 则显确定性进度）。
          _setLoadingPhase(_VideoLoadPhase.downloadingSubtitle);
          // host 默认字幕**下载失败不等于播放失败**：此前这一段没有局部 try/catch，
          // 任何非 2xx（飞牛返回 HTML 登录页、Emby 图形轨抽取 500、旧 host 无该端点）
          // 都冒到外层 catch → `_failed = true`，整集被判成「播放失败」，而视频流
          // 本身明明能放（用户报「远端字幕用不了 = 整个视频打不开」）。与上面
          // `embedded:<n>` 重放分支同款：失败只 debugPrint、不设 externalSub / cues
          // 保持空、字幕菜单如实显示无字幕，视频照常起播；加载阶段由 _applyLoad
          // 接着推进（buffering → 首帧）。
          try {
            final File subtitle = await remote.subtitleSources
                .downloadDefaultSubtitle(
                  identity,
                  fileName: urls.subtitleFileName,
                  sidecars: seq.state.remoteSidecarSubtitles,
                  onProgress: (double progress) {
                    // TODO-1213：字幕下载确定性进度 → 加载态显进度条 + 百分比。
                    if (!mounted) return;
                    setState(() => _subtitleProgress = progress);
                  },
                );
            cues = await _loadExternalSubtitleCues(subtitle.path, info.id);
            externalSub = subtitle.path;
            seq.state.remoteSubtitlePath = subtitle.path;
          } on Exception catch (e) {
            debugPrint(
              '[VideoFushiPage] remote default subtitle download failed '
              '(video continues without subtitles): $e',
            );
          }
        }
      }
      if (!seq.isCurrent || !mounted) return;
      // 用户锁了画质档：打开之前就换成新流里的那一档（BUG-6968）。它与下面的
      // [_applyLoad] 之间不能再有 await——期间用户改档就对不上了。
      final StreamQualityBinding quality = await _bindLockedQuality(
        seq,
        urls,
        client,
      );
      if (!seq.isCurrent || !mounted) return;
      // 每集一本书的列表：[_currentEpisode] 是本书在选集列表里的位置，由列表维护（列表
      // 可能在取流途中才到），取流的集下标恒 0，不能拿它覆盖。
      if (!_streamBookEpisodes) _currentEpisode = index;
      seq.state.separatedAudioFallbackUrl = separatedAudioFallbackStreamUrl(
        urls,
      );
      if (restoring != null && !restoring.primary.yieldsToUser) {
        // 槽里不是用户这一集里选的：选择态从这次恢复的结果写起，不留上一集 / 上一版本的。
        seq.state.playerBoundPrimarySource = null;
        _currentSubtitleSource = null;
      }
      await _separatedAudio.runLoad<void>(
        () => _applyLoad(
          session: seq,
          restores: restoring,
          restoredSubtitleSource: restoredPrimarySource,
          videoPath: null,
          mediaUri: quality.mediaUri ?? urls.streamUrl,
          quality: quality,
          cues: cues,
          title: info.title,
          initialPositionMs: initialPositionMs,
          startIntent: startIntent,
          externalSubtitlePath: externalSub,
          // TODO-1280：分离流的 audio-only 流作为播放音轨，随 load 在恢复 seek + play() 之前
          // 外挂，libmpv 才会让它与视频时间轴同步出声（修「初始无声、跳转后才有声」）；不再等
          // load 返回后才挂（那时 play 已开始，新加音轨不会自动 seek 到当前位置 → 无声）。
          externalAudioTrackUrl: quality.audioTrackUrl ?? urls.audioStreamUrl,
          // EXlaIL2eKQ：在线源扩展的可选外挂音轨（DASH 分离流的唯一音频 / 替代配音），
          // 同一时机 `audio-add ... auto` 外挂，交给 mpv 默认选轨。
          externalAudioTracks: urls.externalAudioTracks,
          // 蓝光标题：host 下发段表，按本地蓝光同一套 EDL 播放（光盘菜单远端不可用）。
          remoteDiscTitle: urls.discTitle,
          silentRecovery: silentRecovery,
          preserveSubtitles: reuseCurrentSubtitles,
        ),
      );
      if (seq.isCurrent && mounted && !_failed) {
        _startRemotePlaybackSession(playback, initialPositionMs);
        // 互联「自动」画质档：新的一条流，重新开始观察网况（换集与换档都经这里）。
        _restartAdaptiveQuality();
        if (backendDefaultPlan == RemoteBackendDefaultSubtitlePlan.listOnly) {
          unawaited(
            _listRemoteBackendDefaultSubtitle(
              remote.subtitleSources,
              fileName: urls.subtitleFileName,
              seq: seq,
            ),
          );
        }
      }
      // 以下都是「本程这一集」的收尾写入：载入途中用户又换了集（seq 前进），新的一程
      // 已接管字幕选择态与制卡源，作废的这一程不得再写（BUG-4997）。
      if (!seq.isCurrent || !mounted) return;
      final VideoPlayerController? loadedController = _controller;
      if (playerRenderedTrack != null &&
          restoring != null &&
          restoring.primary.isCurrent &&
          loadedController != null &&
          seq.isCurrent &&
          mounted &&
          !_failed) {
        // BUG-2590：mpv 轨表 load 后才有，此时再把上次选的轨交给 libmpv 解码回流（BUG-2648）；
        // 选不中（轨已变）静默无字幕，不阻断播放。
        // 图形轨同样在这时交给 libmpv 自绘（逐句时间表随选轨建立）。
        unawaited(
          playerRenderedTrack.isText
              ? _showRemoteEmbeddedTrackViaPlayer(
                  loadedController,
                  playerRenderedTrack,
                  ticket: restoring.primary,
                  source: _remoteEmbeddedSubtitleSource(playerRenderedTrack),
                  label: _remoteEmbeddedSubtitleLabel(playerRenderedTrack),
                )
              : _showRemoteGraphicTrackViaPlayer(
                  remote.subtitleSources,
                  loadedController,
                  playerRenderedTrack,
                  ticket: restoring.primary,
                  source: _remoteEmbeddedSubtitleSource(playerRenderedTrack),
                  label: _remoteEmbeddedSubtitleLabel(playerRenderedTrack),
                ),
        );
      }
      // TODO-1301（BUG-600）：制卡音频源与批量制卡守卫（youtube_clip_miner.dart:67）完全
      // 一致——muxed 挖矿流自带音轨时置 null，让引擎回落 miningSource(muxed 360p) 抽音频
      // （实测 2s 出 AAC）；仅无 muxed 的纯分离流才指向 audio-only 流。此前无条件指向
      // audio-only DASH 流 → ffmpeg `-ss` HTTP seek stall→120s 超时→无句子音频，且
      // requireAudio 默认 true 致 mine 整卡 abort→已抽好的 GIF 连坐丢弃（既无音频也无 GIF）。
      // 播放音轨已在 _applyLoad→controller.load 内、seek/play 之前外挂（见上
      // externalAudioTrackUrl），此处只补制卡侧（时序无关）。
      _controller?.setMiningAudioSourceOverride(
        urls.miningVideoHasAudio ? null : urls.audioStreamUrl,
      );
      // TODO-1000（BUG-528）：制卡 GIF/帧改用低分辨率流（muxed 360p 等）。_applyLoad 已把
      // miningSource 设成了播放流（可达 4K）——从 4K 流网络抽 GIF 会超时，这里覆盖成小流。
      if (urls.miningVideoUrl != null) {
        _controller?.setMiningSourceOverride(urls.miningVideoUrl);
      }
      // TODO-1302/1307 track-list-first：快解析 gate 起播后（首帧就绪、不阻塞播放）异步解析
      // YouTube 字幕**轨列表**填字幕轨选择器 + 自动应用最佳轨（懒下载其 cue）。仅 YouTube 客户端
      // （youtubeCaptionsUrl 非空）触发；见 [_resolveDeferredYoutubeCaptionTracks]。
      if (client is UrlStreamVideoClient && client.youtubeCaptionsUrl != null) {
        unawaited(_resolveDeferredYoutubeCaptionTracks(client, seq));
      }
      // 制卡 / 整集音频的流地址刚定下来：「打开就生成字幕」可能就在等这一刻。
      if (seq.isCurrent) _maybeRunSubtitleGenerateLaunch();
      // 起播途中分离音轨已被拒（控制器记了账、当时有载入在途没处理）：现在收尾处理。
      if (seq.isCurrent && mounted && !_failed) {
        unawaited(_recoverFromExternalAudioFailure());
      }
    } on Exception catch (e, stack) {
      debugPrint(
        '[VideoFushiPage] remote episode $index load failed: $e\n$stack',
      );
      ErrorLogService.instance.log('VideoFushi.remoteEpisode', e, stack);
      // 已作废的一程（用户在它取流 / 载入途中又换了集）失败与页面无关：新的一程正在载入
      // 或已经在播，把页面置成失败态会盖住它（BUG-4997）。
      if (mounted && seq.isCurrent) {
        seq.state.endStreamSwap(opened: false);
        _markLiveChannelUnavailable();
        setState(() {
          _failed = true;
          _failureHealsOnOpen = false;
          _failReason = _describeLoadFailure(e);
          _failTorrentVideo = e is AnimeSourceTorrentVideoException ? e : null;
        });
      }
      // 合集换集取流失败：当前成员指针已在上面切到目标集，而 [_currentEpisode] 没推进、
      // 播放器里仍是旧集——把指针拨回旧集，退出时的断点落库 / 观看统计才不会把旧集的
      // 位置记到目标集名下。重试要去的集由 [_remoteLastAttemptedEpisode] 记着。
      if (seq.isCurrent && _currentEpisode >= 0) {
        remote.activateMember(_currentEpisode);
      }
    } finally {
      // 只清自己这一程的 OSD：更新的一程（seq 更大）已接管它。dispose() 不 bump
      // seq 而 _remoteSwitchPhase 已 dispose，换集在途（桥超时可达 45 s）退出页面
      // 后取流回来不能再写它，否则 debug 断言 used after being disposed。
      if (mounted && switching && seq.isCurrent) {
        _remoteSwitchPhase.value = null;
      }
    }
  }

  /// TODO-1302/1307 track-list-first：快解析 gate 起播后异步解析 YouTube 字幕**轨列表**
  /// （[resolveYoutubeCaptionTracks]，单次 getPlayerResponse，**不下载 cue 正文**），回填
  /// [UrlStreamVideoClient.youtubeCaptionTracks] 填字幕轨选择器——列表出现不依赖 cue 就绪，
  /// 修「快加载致字幕整个消失」的回归。再自动应用最佳轨（人工>ASR·精确语言，
  /// [pickBestYoutubeCaptionTrack]，懒下载其 cue）以保留「字幕默认显示」。
  ///
  /// 用户在解析间隙已关字幕 / 选别的（[_currentSubtitleSource]!=null 或
  /// [_episode.remoteSubtitleUserDismissed]）时只填列表、不抢占。best-effort：无字幕轨静默返回，视频照播。
  Future<void> _resolveDeferredYoutubeCaptionTracks(
    UrlStreamVideoClient client,
    VideoEpisodeSession seq,
  ) async {
    final String? captionsUrl = client.youtubeCaptionsUrl;
    if (captionsUrl == null) return;
    // 母语（autoTranslate 目标）= 当前 UI locale（TODO-1314 A3 母语对照）。
    final String nativeLang = LocaleSettings.currentLocale.languageCode;
    final List<YoutubeCaptionTrack> tracks = await resolveYoutubeCaptionTracks(
      captionsUrl,
      preferLang: _subtitleLanguageTag,
      autoTranslateTo: nativeLang,
    );
    if (!mounted || !seq.isCurrent) return;
    if (tracks.isEmpty) return;
    // 列表先立即可见（字幕轨选择器渲染这些轨；不依赖 cue 下载成败）。
    client.setYoutubeCaptionTracks(tracks);
    setState(() {});
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    bool stillUnset() =>
        seq.isCurrent &&
        _currentSubtitleSource == null &&
        !seq.trackHeldByUser(VideoTrackLine.primarySubtitle) &&
        !seq.state.remoteSubtitleUserDismissed;
    // 用户已选别的字幕 / 关字幕：只填列表（可再选），不覆盖选择。
    if (!stillUnset()) return;
    // 默认自动应用最佳轨（等价「字幕默认可见」）：懒下载其 cue → overlay。
    final YoutubeCaptionTrack? best = pickBestYoutubeCaptionTrack(
      tracks,
      preferLang: _subtitleLanguageTag,
    );
    if (best == null) return;
    await _applyYoutubeCaptionTrack(
      controller,
      best,
      // 正文下载期间用户自己选了字幕 / 关了字幕，或换了流：不再自动应用。
      autoStillWanted: stillUnset,
    );
  }

  /// 起播前读一次页面级播放偏好：按条目 / 系列记的倍速与音量（逐条播放设置表），以及
  /// 字幕样式、asbplayer 配置、控件布局、自定义动作、窗口跟随视频比例、画面 fit、HDR 输出
  /// 这些全局设置。
  ///
  /// 本地（[_initVideo]）、远端（[_initRemote]）、远端光盘（[_initRemoteDisc]）、网页
  /// （[_initWebSource]）四个起播入口都只调这一处，不各抄一份：此前各入口各抄一段、
  /// 各漏一块——远端漏读 fit / HDR（BUG-2691）、远端与网页漏读窗口比例锁、远端光盘
  /// 整段没读（音量 / 倍速恒为 100 / 1.0，BUG-5755）。
  Future<void> _restorePagePlaybackPreferences() async {
    _playbackSpeed = await _readPersistedSpeed();
    _playbackVolume = await _readPersistedVolume();
    // 等读库时页面可能已经关掉，那时布局 notifier 都已释放。
    if (!mounted) return;
    for (final VoidCallback read in _playbackPrefReaders.values) {
      read();
    }
    _videoHdrOutputMode = appModel.prefsRepo.videoHdrOutputMode;
  }

  /// 读持久化倍速（无则 1.0）：作为播放列表合集某一集打开时系列值优先、回退本条目值
  /// （[VideoPlaybackSettingsStore.speed]，video-s2-2）。
  Future<double> _readPersistedSpeed() async {
    final double v =
        await _playbackSettings.speed(
          videoUid: _activeBookUid,
          collectionId: widget.playlistCollectionId,
        ) ??
        1.0;
    return v.clamp(0.25, 4.0).toDouble();
  }

  /// 读持久化音量（无则 100）：系列值优先、回退本条目值
  /// （[VideoPlaybackSettingsStore.volume]，cehHSgF04K）。
  Future<double> _readPersistedVolume() async {
    final double v =
        await _playbackSettings.volume(
          videoUid: _activeBookUid,
          collectionId: widget.playlistCollectionId,
        ) ??
        100.0;
    // 不按当前 mpv 配置的音量上限收：那是播放器输出的事（[VideoPlayerController.maxVolume]），
    // 在这里收会让上限低的配置改掉用户存的音量。
    return clampVideoVolumeToCeiling(v);
  }

  /// 远端视频起播字幕调轴：host 下发值（[info].delayMs@delayUpdatedAtMs）与本地
  /// prefs 经 [resolveDelayLww]「严格较新者胜」。平局（两侧都无戳 = 本机从未调过、
  /// host 也无带戳记录）跟随 host（保留 BUG-996 行为）；本机调过而 host 无新主张
  /// 时本机值胜——这正是「退出重进归 0」的修复点。
  Future<int> _resolveRemoteInitialDelayMs(
    RemoteVideoInfo info,
    String uid,
  ) async {
    final VideoPlaybackSettingsRow? local = await _playbackSettings.row(uid);
    final ({int delayMs, int updatedAtMs}) winner = resolveDelayLww(
      aDelayMs: info.delayMs,
      aUpdatedAtMs: info.delayUpdatedAtMs,
      bDelayMs: local?.delayMs ?? 0,
      bUpdatedAtMs: local?.delayAt ?? 0,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    return winner.delayMs.clamp(
      -kVideoSubtitleDelayLimitMs,
      kVideoSubtitleDelayLimitMs,
    );
  }

  // ── 远端播放偏好（播放偏好同步泛化批）：逐条播放设置表的带戳字段 ───────────
  // 值 null 且戳 > 0 = 「显式清除」，与「从未设过」（戳 0）区分。与 host 侧
  // getVideoPlayback 同一张表、同一语义。

  /// 逐条视频播放设置的读写口。
  VideoPlaybackSettingsStore get _playbackSettings =>
      VideoPlaybackSettingsStore(appModel.database);

  /// 字幕选择的存取策略（H7 第二步，BUG-5839）：落点由后端给出——本机库书写库行，
  /// 远端写偏好并把副字幕上报 host，流式原盘会话只在内存。页面不再按后端挑落点。每次
  /// 取都按此刻的后端与「单视频 / 合集里的一集」定下来，回看期间暂存的写入用的是选择
  /// 那一刻的策略。
  VideoSubtitleStore get _subtitleStore => _backend.subtitleStore(
    VideoSubtitleStoreDeps(
      library: widget.repo,
      playbackSettings: _playbackSettings,
      prefs: appModel.prefsRepo,
      singleVideo: _episodes.isEmpty,
    ),
  );

  /// 记下 [key] 那一集的主字幕选择（[SubtitleTrackOff] = 显式关闭；参数见
  /// [VideoSubtitleStore.savePrimary]）。卡片片段回看中暂存，继续观看时补存（BUG-3490）；
  /// 策略在调用这一刻取定。
  ///
  /// 远端后端同时按**这一刻**本集的轨表记下这条选择的轨描述（BUG-5464，
  /// [describeRemoteSubtitleChoice]）：远端合集里没选过字幕的兄弟成员靠它按语言 + 标题
  /// 沿用（[_inheritedRemoteSubtitleSource]）。描述不了的选择（关闭、本机档、后端默认）
  /// 删掉旧描述。选择值本身的格式不变。
  Future<void> _savePrimarySubtitle(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref, {
    List<AudioCue> cues = const <AudioCue>[],
    bool replaceStoredCues = false,
  }) async {
    final VideoSubtitleStore store = _subtitleStore;
    final String? source = ref?.persisted;
    final RemoteSubtitleChoiceDescriptor? descriptor = source == null
        ? null
        : _driver.subtitleRoute.describePrimaryChoice(source);
    await _saveReviewableChoice(
      _ReviewChoiceKind.primarySubtitle,
      () => store.savePrimary(
        key,
        ref,
        cues: cues,
        replaceStoredCues: replaceStoredCues,
        descriptor: descriptor,
      ),
    );
  }

  /// 远端合集里本成员（[member]）自己没有字幕选择时，沿用兄弟成员最近一次的选择
  /// （BUG-5464）：返回本成员自己的选择编码（`off:` / `embedded:<n>` /
  /// `hostsidecar:<文件名>`），沿用不了返回 null。
  ///
  /// 兄弟成员的选择与描述读 prefs（`video_remote_subtitle` / `_descriptor`），播放时刻读
  /// 进度表 `video_progress`（与开播断点判定同一真相源，[VideoProgressStore.readMany]）；
  /// 挑选与落轨都是纯函数（[pickLatestRemoteSiblingSubtitleChoice] /
  /// [resolveRemoteInheritedSubtitleSource]）。不为读兄弟成员的轨表去 host 开取流会话：
  /// 没有描述的旧选择不沿用。
  Future<String?> _inheritedRemoteSubtitleSource(
    RemoteVideoInfo member, {
    required RemoteVideoPlaybackBackend remote,
    required List<RemoteVideoEmbeddedSubtitleTrack> embeddedTracks,
    required List<RemoteVideoSidecarSubtitle> sidecars,
  }) async {
    final Map<String, String> sources =
        appModel.prefsRepo.remoteSubtitleSources;
    final Map<String, RemoteSubtitleChoiceDescriptor> descriptors =
        appModel.prefsRepo.remoteSubtitleDescriptors;
    final List<RemoteVideoInfo> candidates = <RemoteVideoInfo>[
      for (final RemoteVideoInfo m in remote.members)
        if (m.id != member.id &&
            isInheritableRemoteSubtitleChoice(
              sources[PreferencesRepository.remoteSubtitleKey(m.id, 0)],
              descriptors[PreferencesRepository.remoteSubtitleKey(m.id, 0)],
            ))
          m,
    ];
    if (candidates.isEmpty) return null;
    final Map<VideoProgressKey, VideoProgress> progress =
        await VideoProgressStore.of(
          appModel.database,
        ).readMany(<String>[for (final RemoteVideoInfo m in candidates) m.id]);
    final List<RemoteMemberSubtitleMemory> memories =
        <RemoteMemberSubtitleMemory>[
          for (final RemoteVideoInfo m in candidates)
            (
              memberId: m.id,
              subtitleSource:
                  sources[PreferencesRepository.remoteSubtitleKey(m.id, 0)],
              descriptor:
                  descriptors[PreferencesRepository.remoteSubtitleKey(m.id, 0)],
              playedAt: progress[VideoProgressKey(m.id)]?.positionAt ?? 0,
            ),
        ];
    final RemoteSiblingSubtitleChoice? choice =
        pickLatestRemoteSiblingSubtitleChoice(
          memories,
          currentMemberId: member.id,
        );
    if (choice == null) return null;
    return resolveRemoteInheritedSubtitleSource(
      choice: choice,
      embeddedTracks: embeddedTracks,
      sidecars: sidecars,
      videoFileName: member.fileName,
    );
  }

  /// [_savePrimarySubtitle] 的不等版（选择已应用，落库在后台）。
  void _rememberPrimarySubtitle(EpisodeProgressKey key, SubtitleTrackRef? ref) {
    unawaited(_savePrimarySubtitle(key, ref));
  }

  /// 记下 [key] 那一集的副字幕选择（`null` = 显式清除）。卡片片段回看中暂存，继续观看
  /// 时补存（BUG-3490）；策略在调用这一刻取定。
  Future<void> _saveSecondarySubtitle(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref,
  ) async {
    final VideoSubtitleStore store = _subtitleStore;
    await _saveReviewableChoice(
      _ReviewChoiceKind.secondarySubtitle,
      () => store.saveSecondary(key, ref),
    );
  }

  /// 本机字幕档 [path] 登记进（[add]）/ 移出 [key] 那一集的清单（落点见
  /// [VideoSubtitleStore.rememberLocalFile]），不等结果。策略在调用这一刻取定。
  ///
  /// 取策略要读偏好仓（[VideoSubtitleStoreDeps.prefs]），所以放在异步体里：失败落在这个
  /// Future 上、不从调用方同步抛出——调用方可能正处在自己的 `try` 里（图形字幕 OCR 收尾
  /// 登记产物），不能被它当成本流程的失败接住吞掉。上面两个存取入口同样是 `async`。
  void _rememberLocalSubtitleFile(
    EpisodeProgressKey key,
    String path, {
    required bool add,
  }) {
    unawaited(() async {
      await _subtitleStore.rememberLocalFile(key, path, add: add);
    }());
  }

  /// [_saveSecondarySubtitle] 的不等版。
  void _rememberSecondarySubtitle(
    EpisodeProgressKey key,
    SubtitleTrackRef? ref,
  ) {
    unawaited(_saveSecondarySubtitle(key, ref));
  }

  /// best-effort 上报播放偏好带戳字段到 host（能力探测 + 吞错；调整哪个字段就
  /// 只带哪个字段，host 逐字段 LWW 合并）。旧 host 无端点 / 离线只记日志。
  void _pushRemotePlayback(String uid, VideoPlaybackSyncState state) {
    final RemoteVideoPlaybackSync? client = _backend
        .capability<RemoteVideoPlaybackSync>();
    if (client == null) return;
    unawaited(() async {
      try {
        await client.putRemoteVideoPlayback(uid, state);
      } catch (e) {
        debugPrint('[VideoFushiPage] remote playback upload failed: $e');
      }
    }());
  }

  /// 播放选择落点的键（[_PlaybackChoiceKey]），在切换那一刻按 [key] 那一集捕获。
  _PlaybackChoiceKey _playbackChoiceKey(EpisodeProgressKey key) => (
    progressUid: key.uid,
    bookUid: _activeBookUid,
    collectionId: widget.playlistCollectionId,
  );

  // ── 播放选择（音轨 / 调轴）的两种落点，由 [_VideoPlaybackDriver] 选 ──
  //
  // 远端流：client 没有 VideoBooks 行（旧路径按远端 uid UPDATE 是静默 0 行，选择落在
  // 空气里、重进又被 host 清单值盖掉），按稳定远端 uid（合集连播 = 当前成员 id，与断点键
  // [RemoteVideoPlaybackBackend.episodeIdentity] 同构）落带戳键对 + best-effort 上报 host
  // （逐字段 LWW，host 本机与其它设备跟随；失败只记日志，本地已写不阻塞播放）。
  // 其余（本机库书 / 原盘会话 / 网页档）：合集写系列级（repo 把值 + now 镜像进全体成员的
  // 逐条设置带戳字段），单视频把值与戳同行写进逐条播放设置——本机播放与互联 LWW 读同一份。

  Future<void> _saveRemoteAudioTrack(String trackId, String uid) async {
    final int nowMs = await _playbackSettings.stampAudioTrack(uid, trackId);
    _pushRemotePlayback(
      uid,
      VideoPlaybackSyncState(audioTrackId: trackId, audioTrackAt: nowMs),
    );
  }

  Future<void> _saveLibraryAudioTrack(
    String trackId,
    _PlaybackChoiceKey key,
  ) async {
    final int? collectionId = key.collectionId;
    if (collectionId != null) {
      await widget.repo.updateCollectionAudioTrackId(collectionId, trackId);
    } else {
      await _playbackSettings.stampAudioTrack(key.bookUid, trackId);
    }
  }

  Future<void> _saveRemotePrimaryDelay(int delayMs, String uid) async {
    final int nowMs = await _playbackSettings.stampDelay(uid, delayMs);
    _pushRemotePlayback(
      uid,
      VideoPlaybackSyncState(delayMs: delayMs, delayAt: nowMs),
    );
  }

  Future<void> _saveLibraryPrimaryDelay(
    int delayMs,
    _PlaybackChoiceKey key,
  ) async {
    final int? collectionId = key.collectionId;
    if (collectionId != null) {
      await widget.repo.updateCollectionSubtitleDelayMs(collectionId, delayMs);
    } else {
      await _playbackSettings.stampDelay(key.bookUid, delayMs);
    }
  }

  /// 副字幕调轴入同步通道（TODO-2837）：null（回跟随）也是一次带戳写，清除同样跨设备
  /// 收敛。
  Future<void> _saveRemoteSecondaryDelay(int? delayMs, String uid) async {
    final int nowMs = await _playbackSettings.stampSecondaryDelay(uid, delayMs);
    _pushRemotePlayback(
      uid,
      VideoPlaybackSyncState(
        secondaryDelayMs: delayMs,
        secondaryDelayAt: nowMs,
      ),
    );
  }

  /// 合集内系列级写入同时把值 + now 盖进全体成员的逐条设置（含本集）；重置为跟随时
  /// 同样清掉本集的逐条值（消除回退复活特例）。
  Future<void> _saveLibrarySecondaryDelay(
    int? delayMs,
    _PlaybackChoiceKey key,
  ) async {
    final int? collectionId = key.collectionId;
    if (collectionId != null) {
      await widget.repo.updateCollectionSecondarySubtitleDelayMs(
        collectionId,
        delayMs,
      );
    } else {
      await _playbackSettings.stampSecondaryDelay(key.bookUid, delayMs);
    }
  }

  /// 远端起播音轨：本地带戳选择严格新于 host → 本地；否则跟随 host 下发
  /// （系列级 ?? row 基底或对端带戳值）。平局（双 0）= 都没选过 → host 基底。
  Future<String?> _resolveRemoteInitialAudioTrackId(
    RemoteVideoInfo info,
    String uid,
  ) async {
    final VideoPlaybackSettingsRow? local = await _playbackSettings.row(uid);
    return (local?.audioTrackAt ?? 0) > info.audioTrackUpdatedAtMs
        ? local!.audioTrackId
        : info.audioTrackId;
  }

  /// 远端起播副字幕来源（TODO-2837 副字幕入同步通道）。值可能是对端设备的本地
  /// 文件路径——恢复侧文件不存在自然跳过，无特例分支。
  Future<String?> _resolveRemoteInitialSecondarySource(
    RemoteVideoInfo info,
    String uid,
  ) async {
    final VideoPlaybackSettingsRow? local = await _playbackSettings.row(uid);
    return (local?.secondarySubtitleAt ?? 0) > info.secondarySubtitleUpdatedAtMs
        ? localSubtitleSourceText(local!.secondarySubtitle)
        : info.secondarySubtitleSource;
  }

  /// 远端起播副字幕独立调轴（null = 跟随主字幕；「显式清除」也带戳同步）。
  Future<int?> _resolveRemoteInitialSecondaryDelayMs(
    RemoteVideoInfo info,
    String uid,
  ) async {
    final VideoPlaybackSettingsRow? local = await _playbackSettings.row(uid);
    final int? winner =
        (local?.secondaryDelayAt ?? 0) > info.secondaryDelayUpdatedAtMs
        ? local!.secondaryDelayMs
        : info.secondaryDelayMs;
    return winner?.clamp(
      -kVideoSubtitleDelayLimitMs,
      kVideoSubtitleDelayLimitMs,
    );
  }

  /// 远端视频开播位置（TODO-653/885）：在 host 真相（[info] 随清单带回的整书 positionMs，
  /// 仅对起播集 [episodeIndex]==currentEpisode 有意义）与本地按集断点之间「取较新时间
  /// 戳」（[VideoProgressStore.resumePoint]）。host 进度新于本地时跨设备恢复；本地新于 host 时
  /// 不被旧 host 回退。非起播集清单不带进度，只比本地按集断点与互联 host 按集断点。
  /// BUG-4304：本机断点读库（不读 prefsRepo 内存缓存——互联 sweep / 冲突弹窗只写库）、
  /// 互联 host 再读一次此刻断点，见 [resolveRemoteVideoResumeMs]。首开与换集 / 连播
  /// （[_loadRemoteEpisode] 无 override）都走这里。[askHost] 为 false 时不再问互联
  /// host（三方判定读 host 已失败、只要离线回退值时）。
  Future<int> _resolveRemoteInitialPositionMs(
    RemoteVideoClient client,
    RemoteVideoInfo info,
    EpisodeIdentity identity, {
    bool askHost = true,
  }) {
    // host 的 info.positionMs 是整书/当前集进度，只对 host 的 currentEpisode 那集叠加；
    // 其它集 host 没带进度 → 退本地按集 prefs。
    final bool hostProgressApplies =
        !info.isPlaylist || identity.hostEpisodeIndex == info.currentEpisode;
    return resolveRemoteVideoResumeMs(
      db: appModel.database,
      client: client,
      uid: identity.progressKey.uid,
      episodeIndex: identity.hostEpisodeIndex ?? HostEpisodeIndex.single,
      askHost: askHost,
      listedCompleted: hostProgressApplies && info.completedAt != null,
      listed: hostProgressApplies
          ? (positionMs: info.positionMs, updatedAtMs: info.positionUpdatedAtMs)
          : (positionMs: 0, updatedAtMs: 0),
    );
  }

  /// 远端视频断点位置持久化（controller 每秒至多一次回调 / flush / dispose）。
  ///
  /// 断点落本机进度表（[_recordProgress]，与本地 [_recordLocalProgress] 同一个写入口；
  /// 离线时仍可恢复）。[identity] 是**这个位置所属那一程**的身份（载入时绑进控制器的
  /// 写入回调、换集时由旧一程的收尾传入），不在写入时现读「当前集」——换集途中旧播放器
  /// 的最后几拍不会落到新一集的键上。键：合集模式 = (成员 id, 0)（成员天然隔离，书架
  /// 上的在线源集就是它自己那一行）；单视频 / 书架流媒体书 = (_activeBookUid, 0)；
  /// host-playlist = (_activeBookUid, 集号)。
  ///
  /// 门槛按后端（`ProgressPolicy`）：远端流近起点不记（BUG-996），直播频道
  /// （[_liveChannel]）一律不记断点（[streamProgressSource]），只记「最近看过」
  /// （[_VideoLiveChannel._noteLiveChannelPlaying]）。
  ///
  /// TODO-653：落了本机就把同一拍（同一个戳）best-effort 上报到 host（跨设备同步真相
  /// 源）。上报失败（离线 / 旧 host 无端点）只记日志不抛——本机已写，不阻塞播放也不丢
  /// 进度。
  Future<void> _recordAndReportRemoteProgress(
    RemoteVideoPlaybackBackend remote,
    EpisodeIdentity identity,
    int posMs,
  ) async {
    final int clamped = posMs < 0 ? 0 : posMs;
    final String keyUid = identity.progressKey.uid;
    final int episodeIndex = identity.progressKey.episodeIndex;
    final HostEpisodeIndex hostEpisode =
        identity.hostEpisodeIndex ?? HostEpisodeIndex.single;
    _noteLiveChannelPlaying(clamped);
    final int? nowMs = await _recordProgress(
      VideoProgressKey(keyUid, episodeIndex: episodeIndex),
      clamped,
      source: streamProgressSource(isLiveChannel: _liveChannel),
    );
    if (nowMs == null) return;
    // 上报给**这个位置所属那一程**的来源（跨来源合集换集途中旧一程的收尾也不串源）。
    final RemoteVideoClient client = remote.clientFor(identity);
    try {
      // BUG-3367：互联 host 的当前集 / 单视频（集号 0，正是 sweep 同步的那一行）走与
      // sweep 同一入口，上报成功即推进位置基线——否则顺序接力（本机看完、另一台接着
      // 看）会被下轮 sweep 误判成冲突。host-playlist 的非首集 sweep 不同步，也就不记
      // 基线。
      final InterconnectSyncBackend? reportHost = !hostEpisode.isPlaylistEpisode
          ? interconnectHostOf(client)
          : null;
      if (reportHost != null) {
        await _remoteSessionFor(
          reportHost,
        ).report(keyUid, (positionMs: clamped, updatedAtMs: nowMs));
      } else {
        await _remoteReportGate.position(
          client,
          keyUid,
          clamped,
          nowMs,
          episodeIndex: hostEpisode,
        );
      }
    } catch (e) {
      debugPrint('[VideoFushiPage] remote position upload failed: $e');
    }
  }

  /// 起播上报（Jellyfin / Emby 的 `/Sessions/Playing`）：流已打开、controller 就绪后
  /// 调一次。此前本仓从不发它，服务器没见过 Start，仪表盘「正在播放」看不到本客户端、
  /// 后续 Progress / Stopped 也没有会话可关联。失败只记日志（离线 / 兼容层无端点）。
  void _startRemotePlaybackSession(
    RemotePlaybackInstance playback,
    int positionMs,
  ) {
    if (_sourceReviewActive) return;
    final RemoteVideoClient client = playback.client;
    if (client is! RemoteVideoPlaybackSession) return;
    // 每条流只发一次 Start：加载途中按下「从这里继续观看」时，就绪回调与加载收尾会
    // 各调一次（BUG-3490）。基线挂在这条流上，新的一条流（换集 / 换档）从 null 起。
    if (playback.lastReportedPlaying != null) return;
    // 起播即「正在播放」（autoPlay）；之后 controller 的 playing 翻转才是暂停 / 继续。
    playback.lastReportedPlaying = true;
    unawaited(
      _remoteReportGate
          .start(
            client as RemoteVideoPlaybackSession,
            playback.info.id,
            positionMs,
          )
          .catchError((Object e) {
            debugPrint(
              '[VideoFushiPage] remote playback start upload failed: $e',
            );
            return false;
          }),
    );
  }

  /// controller 监听：播放态翻转即时上报暂停 / 继续（成熟客户端都这么做；此前心跳
  /// 恒 `IsPaused=false`，用户暂停半小时服务器仍显示在播）。同步回调：上报给此刻
  /// 正在放的那条流。
  void _syncRemotePlaybackPausedState() {
    final RemotePlaybackInstance? playback =
        _episodeSlot.current.remotePlayback;
    if (playback == null) return;
    final bool? last = playback.lastReportedPlaying;
    if (last == null) return;
    final VideoPlayerController? controller = _controller;
    final Object session = playback.client;
    if (controller == null) return;
    if (session is! RemoteVideoPlaybackSession) return;
    final bool playing = controller.isPlaying;
    if (playing == last) return;
    // 媒体尚未打开或恢复 seek 仍在途时不发暂停/继续上报：避免把 0 报给媒体服务器抹掉断点
    // （BUG-6246）；待位置可信后下一次监听再同步状态。
    final int? positionMs = controller.persistablePositionMs;
    if (positionMs == null) return;
    playback.lastReportedPlaying = playing;
    unawaited(
      _remoteReportGate
          .paused(session, playback.info.id, positionMs, paused: !playing)
          .catchError((Object e) {
            debugPrint('[VideoFushiPage] remote pause state upload failed: $e');
            return false;
          }),
    );
  }

  /// 向支持会话生命周期的远端源上报 [playback] 这条流已停止（由
  /// [VideoEpisodeSession.reportRemoteStopped] 认领后调用，每条流只到这里一次）。
  ///
  /// Jellyfin 的 Stopped 不只是最后一次断点写入，还会触发已播放判定、webhook 和
  /// 播放统计；因此只在完成、退出或换集时调用，绝不放进每秒位置心跳。失败只记日志，
  /// 不阻塞离开视频页。
  ///
  /// 卡片片段回看中或 [positionMs] 为 null（媒体尚未打开 / 恢复未落地，BUG-6246）不
  /// 在这里拦：统一交给闸门（[_remoteReportGate]）压住 Stopped、改为只摘会话、停转码
  /// （BUG-5020）——此前直接 return 会让 Jellyfin / Emby 服务端转码 ffmpeg 空转到超时。
  Future<void> _reportRemotePlaybackStopped(
    RemotePlaybackInstance playback,
    int? positionMs,
  ) async {
    final Object stopClient = playback.client;
    if (stopClient is! RemoteVideoPlaybackStop &&
        stopClient is! RemoteVideoPlaybackDetach) {
      return;
    }
    try {
      await _remoteTeardown.track(
        () => _remoteReportGate.stop(stopClient, playback.info.id, positionMs),
      );
    } catch (e) {
      debugPrint('[VideoFushiPage] remote playback stop upload failed: $e');
    }
  }

  /// 本页丢掉 [playback] 这条流（退出 / 换集 / 换档、换线路重载之前，由
  /// [VideoEpisodeSession.releaseRemote] 认领后调用）：让来源释放这次播放在服务端占着
  /// 的资源（BUG-4461，互联 host 的流票与转码）。
  ///
  /// 与 [_reportRemotePlaybackStopped] 分开：停止上报在自然播完时也发，那时页面
  /// 还开着、可回拖重看，流不能作废。这里**同步**调用、不等结果——来源在第一个
  /// await 之前就摘下这次会话的登记，紧接着起的新播放（同一视频 id）不受影响；
  /// 认领在这条流上，晚到的重复调用不会摘掉新会话。回看模式与停止上报同口径
  /// 不发（票按 TTL 过期）。
  void _releaseRemotePlayback(RemotePlaybackInstance playback) {
    if (_sourceReviewActive) return;
    final Object releaseClient = playback.client;
    if (releaseClient is! RemoteVideoPlaybackRelease) return;
    unawaited(releaseClient.releaseRemoteVideoPlayback(playback.info.id));
  }

  /// [session] 这条流的位置写到哪（TODO-559：远端无 DB 行，按稳定键落 prefs 并上报）；
  /// null = 不写。[quality] 是这条流放的那一档，在播就顺带给它记一笔（BUG-6968）。
  ///
  /// 流式原盘会话的标题在 host 的库里，本机没有行可写。远端断点会经客户端上报：登记进
  /// [_remoteTeardown]，dispose 里 controller 的最后一次写入还在途时，本页自建的客户端
  /// 不先关（BUG-5012）。
  Future<void> Function(String bookUid, int positionMs)? _positionWriterFor(
    VideoEpisodeSession session,
    LoadedVideoQuality? quality,
  ) {
    final Future<void> Function(String, int)? recordPosition =
        switch (_backend) {
          RemoteDiscVideoPlaybackBackend() => null,
          final RemoteVideoPlaybackBackend remote =>
            (String _, int posMs) => _remoteTeardown.track(
              () => _recordAndReportRemoteProgress(
                remote,
                session.identity,
                posMs,
              ),
            ),
          LocalVideoPlaybackBackend() ||
          WebVideoPlaybackBackend() => _recordLocalProgress,
        };
    if (quality == null || recordPosition == null) return recordPosition;
    return (String uid, int posMs) {
      quality.notePlaying(posMs);
      return recordPosition(uid, posMs);
    };
  }

  /// 同一集重载到 [positionMs]：换线路 / 手动换档 / 自适应换档 / 换版本 / 断流恢复共用
  /// （HBK-AUDIT-005）。[from] 是调用方在**发起时**（它自己的第一个 await 之前）捕获的
  /// 那一程；次序与每个异步边界的复核在 [VideoEpisodeSlot.reload]。返回本程是否收尾
  /// 成功（false = 页面没了或已被换集接管）。
  Future<bool> _reloadRemoteEpisode(
    VideoEpisodeSession from, {
    required int positionMs,
    bool silentRecovery = false,
  }) async {
    // 问停止、取流那几秒也算在换流途中；载入接着同一次（[_applyLoad]）。
    if (from.isCurrent && _controller != null) from.state.beginStreamSwap();
    final VideoEpisodeSession? session = await _episodeSlot.reload(
      from,
      positionMs: positionMs,
    );
    if (session == null || !mounted) return false;
    if (!await _driver.reloadStream(
      session,
      positionMs: positionMs,
      silentRecovery: silentRecovery,
    )) {
      return false;
    }
    return mounted && session.isCurrent;
  }

  /// 远端换集时旧一程的收尾（[VideoEpisodeSlot.open]）：按旧一程的身份落断点再上报
  /// 停止。播放器此刻没有可信位置（还没打开 / 恢复未落地）时只释放与摘除旧流，绝不把 0
  /// 报给服务器（BUG-6246）。
  VideoEpisodeExit _remoteEpisodeExit(RemoteVideoPlaybackBackend remote) {
    final int? positionMs = _controller?.persistablePositionMs;
    if (positionMs == null) return const VideoEpisodeExit.discard();
    return VideoEpisodeExit.flush(
      positionMs: positionMs,
      flush: (EpisodeIdentity identity, int? positionMs) =>
          positionMs == null || identical(identity, EpisodeIdentity.unopened)
          ? Future<void>.value()
          : _recordAndReportRemoteProgress(remote, identity, positionMs),
    );
  }

  /// 载入一个本地视频行：单视频，或本地合集里的一集（统一合集 Phase 3 起每集是独立
  /// VideoBooks 行，换集 `pushReplacement` 到新页、从库里开某一集，都走这里）。
  ///
  /// 字幕优先级：本行自己的选择（[row.subtitleSource] 跨重启保留，含 `off:` 显式关闭；
  /// DB 有 cue 缓存时直接用 / 重解析）> 本行没有选择时沿用同合集兄弟集最近一次的选择
  /// （[_siblingSubtitleChoice]，按描述匹配到本集，BUG-5464）> sidecar 探测 > 字幕文件夹
  /// > 内封轨自动加载。
  /// 本地单视频起播。[session] 是起播入口（[_init] / [_relinkMissingResource]）开的那一
  /// 程：每个 await 之后问它还是不是当前，作废了就停，绝不读「当前一程」顶替。
  Future<void> _loadSingle(
    VideoBookRow row,
    VideoEpisodeSession session,
  ) async {
    // iOS：下面先要读同目录字幕 / 封面等原文件，访问窗口得在第一次读盘前就位
    // （BUG-3697；控制器 load 里还有一道，覆盖不经这里的打开路径）。
    await SourceFolderAccess.instance.ensureForPath(
      rootRegistry.localPathOrEmpty(row.videoPath),
    );
    if (!session.isCurrent) return;
    _loadAlignmentHint = null;
    // 这一集自动挑字幕（同目录外挂 / 字幕文件夹 / 内封轨）的目标语言：读库解析一次，
    // 下面三条兜底与字幕菜单排序共用。
    final String languageTag =
        (await resolveVideoSubtitleLanguageTarget(
          appModel.database,
          row,
          explicitSubtitlePreference: appModel.prefsRepo.jimakuDefaultLanguage,
          globalDefaultContentLanguage: appModel.defaultContentLanguage,
          preferredCollectionId: widget.playlistCollectionId,
        ))?.tag ??
        '';
    if (!session.isCurrent) return;
    _resolvedSubtitleLanguageTag = languageTag;
    final bool subtitleExplicitlyOff =
        row.subtitleSource == StoredSubtitleSource.off;
    // BUG-5464：本行自己没有选择（null / 空；`off:` 是自己的选择）时，兄弟集最近一次的
    // 选择翻译成在本集上的意图。只用于本次加载、不写回本行——用户在本集真正选了才写。
    // 本机解析不了的字幕文件也是本行自己的选择：不拿兄弟集的选择替它。
    final StoredSubtitleSource? ownSubtitleChoice = row.subtitleSource;
    final SiblingSubtitleChoice? siblingChoice = _siblingSubtitleChoice;
    final InheritedSubtitleIntent? inheritedSubtitle =
        ownSubtitleChoice == null && siblingChoice != null
        ? inheritedSubtitleIntent(siblingChoice)
        : null;
    // 库里存逻辑路径（第 3 批 D2）：容器 / 数据根换位置后按本次登记的根解析，不在读时倒推。
    final ({String videoPath, String? subtitleSource}) paths = (
      videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
      subtitleSource: localSubtitleSourceText(row.subtitleSource),
    );
    // video-20：DB 缓存 cue（整表读）改惰性——字幕显式关闭时读了就丢、外挂档重解析
    // 成功时被覆盖，只在真要用它（回退 / 内嵌轨判定 / 兜底链入口）时才读。
    List<AudioCue> cues = const <AudioCue>[];
    String? externalSub = paths.subtitleSource;
    int? graphicStreamIndex;

    // TODO-1246：外挂文本字幕（.srt/.ass/.ssa/.vtt）的真相源是磁盘档案，不是 DB 缓存。
    // DB 里的 AudioCue **不携带**解析期的行内/cue 级样式 markup（[AudioCue.markup] 瞬态、
    // DB 往返丢弃，见 audiobook_model.dart），故单视频重开时 loadCues 命中的 cue 恒
    // `markup==null` → 字幕 overlay 的「尊重字幕自带样式」开关（respectAssStyle）拿不到
    // cueStyle，字幕永远退回 app 统一样式（用户报：开了开关 .ass 自带字体/主色/描边仍不
    // 生效）。当持久化字幕源是仍在磁盘上的外挂文本档案时，直接重解析档案拿回带 markup 的
    // cue（重解析文本档案廉价，不触发 BUG-081 关注的内嵌轨 ffmpeg 重抽取）；重解析空
    // （档案被删/损坏）时保留 DB 缓存 cue（内容仍在、仅缺样式），不倒退功能。
    // 合集里的一集不落 cue（只落源指针），DB 缓存恒空，走下面兜底链 ① 的
    // _restorePersistedSubtitle 重解析磁盘档案，天然带 markup；这里只管有 cue 缓存的单视频。
    final String? rehydratePath = subtitleExplicitlyOff
        ? null
        : await _rehydratableExternalSubtitlePath(externalSub);

    // TODO-1246 补全：**内嵌** ASS/SSA 轨（anime MKV 最常见）的样式真相源是视频容器，
    // 但抽取后的缓存档案（`sub_<n>.ass`，含 [V4+ Styles]）已是磁盘上物化的 .ass。外挂
    // 档案分支（[_rehydratableExternalSubtitlePath]）只认绝对路径、拒 `embedded:<n>`，故
    // 单视频重开内嵌轨仍拿 DB 缓存的无 markup cue（[loadCues] 命中且非空）→ cueStyle==null
    // → 「尊重字幕自带样式」(respectAssStyle) 对内嵌轨完全不生效（用户报「现在完全没用」）。
    // 修复：DB 命中的**文本** cue（cues 非空）且持久化源是内嵌轨时，经
    // [_restorePersistedSubtitle]（与兜底链 ① 同一重解析路径）重解析已抽取的缓存档案，
    // 恢复 cueStyle。缓存命中不触发 ffmpeg 重抽取；图形轨（无文本 cue → cues 为空）不进本
    // 分支，仍由下方 `cues.isEmpty` 分支经 libmpv 画面渲染恢复（不倒退 BUG-122）。
    if (!subtitleExplicitlyOff && rehydratePath == null) {
      cues = await widget.repo.loadCues(_activeBookUid);
    }
    final bool rehydrateEmbedded =
        !subtitleExplicitlyOff &&
        rehydratePath == null &&
        cues.isNotEmpty &&
        SubtitleTrackRef.parse(externalSub) is SubtitleTrackEmbedded;

    // TODO-818：用户显式关闭字幕。哨幕短路两个自动重选向量（sidecar 探测 + 内嵌轨
    // 抽取），externalSub 保持哨兵原样传给 _applyLoad，恢复后仍是关闭态；cues 保持
    // 空（关闭时 rehydratePath 恒 null、rehydrateEmbedded 恒 false，也不读 DB 缓存）。
    if (rehydratePath != null) {
      // 外挂文本字幕：重解析磁盘档案作为真相源，恢复 cue 级 / 行内样式 markup（TODO-1246）。
      final List<AudioCue> reparsed = await _loadExternalSubtitleCues(
        rehydratePath,
        _activeBookUid,
        primeAlignment: true,
      );
      if (!session.isCurrent) return;
      cues = reparsed.isNotEmpty
          ? reparsed
          : await widget.repo.loadCues(_activeBookUid);
      // reparsed 为空（档案被删/损坏）：回退 DB 缓存 cues，仅缺样式不缺内容。
      // **但缓存本身可能就是空的**——合集里的每一集只落字幕源指针、不落 cue
      // （见 _selectSubtitleSource 的 `_episodes.isEmpty` 分支），所以这条支路解析
      // 失败时 cues 恒为空。下面那组兜底因此**不能**继续挂在同一条 else-if 链上，
      // 否则「解析一次没成功」就等于零字幕、零兜底、零提示（用户报：下载的字幕退出
      // 再进就没了，只能重下一次）。见 BUG-1848。
    } else if (rehydrateEmbedded) {
      // 内嵌文本轨：重解析已抽取的缓存档案恢复 cue 级 / 行内样式 markup（TODO-1246）。
      final ({String persisted, List<AudioCue> cues, int? graphicStreamIndex})?
      restored = await _restorePersistedSubtitle(
        videoPath: paths.videoPath,
        persisted: externalSub,
      );
      // BUG-3103：重解析出的是**图形轨**时，库里的 cue 是别的源留下的旧数据——清掉并
      // 把图形轨序号交给播放器渲染；restored 为空（缓存被清 / 容器不可读）时保留 DB
      // 缓存 cues，仅缺样式不缺内容。三种去向见 [mergeRestoredEmbeddedSubtitle]。
      final SubtitleLoadPlan plan = mergeRestoredEmbeddedSubtitle(
        cachedCues: cues,
        persisted: externalSub,
        restored: restored,
      );
      cues = plan.cues;
      externalSub = plan.externalSubtitle;
      graphicStreamIndex = plan.graphicStreamIndex;
    }

    // 兜底链：只要**还没拿到 cue** 就逐级往下试（已确定渲染图形轨时不再试，BUG-3103）。这里刻意独立于上面那条 else-if 链
    // ——上面任何一支「试过但没成功」都必须能落到这里。合集里的每一集没有 DB cue 缓存
    // 兜底（只落字幕源指针），一旦挂在同一条链上，「解析一次没成功」就直接空手收场
    // （BUG-1848）。
    if (!subtitleExplicitlyOff && cues.isEmpty && graphicStreamIndex == null) {
      // ① 优先恢复持久化的字幕源（精确匹配本视频的同一源）。
      if (paths.subtitleSource != null && paths.subtitleSource!.isNotEmpty) {
        final ({
          String persisted,
          List<AudioCue> cues,
          int? graphicStreamIndex,
        })?
        restored = await _restorePersistedSubtitle(
          videoPath: paths.videoPath,
          persisted: paths.subtitleSource,
        );
        if (restored != null) {
          cues = restored.cues;
          externalSub = restored.persisted;
          graphicStreamIndex = restored.graphicStreamIndex;
        }
      }
      // ①b 本行自己没有选择：沿用同合集兄弟集最近一次的选择（BUG-5464）。内封轨按语言 +
      // 轨标题、sidecar 按语言 / 格式后缀匹配到本集；兄弟集关了字幕，本集同样关着起播
      // （externalSub 置关闭哨兵，下面的 sidecar / 文件夹 / 内封轨自动加载一并短路）。
      // 没有对应的源就什么都不动，照常往下兜底。本行有自己的 cue 缓存时轮不到这里。
      if (inheritedSubtitle != null &&
          cues.isEmpty &&
          graphicStreamIndex == null) {
        if (inheritedSubtitle is InheritSubtitleOff) {
          externalSub = const SubtitleTrackOff().persisted;
        } else {
          final ({
            String persisted,
            List<AudioCue> cues,
            int? graphicStreamIndex,
          })?
          inherited = await _restoreInheritedSubtitle(
            videoPath: paths.videoPath,
            intent: inheritedSubtitle,
          );
          if (inherited != null) {
            cues = inherited.cues;
            externalSub = inherited.persisted;
            graphicStreamIndex = inherited.graphicStreamIndex;
          }
        }
      }
    }
    // 自动探测这几层只在「上面都没拿到字幕、也没被关掉」时试：已确定渲染图形轨不再试
    // （BUG-3103），兄弟集关了字幕（①b）也不再试。
    if (!subtitleExplicitlyOff &&
        SubtitleTrackRef.parse(externalSub) is! SubtitleTrackOff &&
        cues.isEmpty &&
        graphicStreamIndex == null) {
      // ② 仍为空：退默认 sidecar 探测。判据只看「还没有 cue」——旧判据额外要求
      // `externalSub == null`，于是「有持久化源、但它恢复不出内容」时连 sidecar 都不试。
      if (cues.isEmpty) {
        final ({String path, List<AudioCue> cues})? sidecar =
            await _detectSidecar(paths.videoPath, _activeBookUid);
        if (sidecar != null) {
          cues = sidecar.cues;
          externalSub = sidecar.path;
        }
      }
      // ②b 同目录没有同名字幕：本系列记住了字幕文件夹（反馈 0PZAhFd1RO）就去里面按
      // 集号认领本集字幕。排在内封轨自动加载（③）前面——文件夹是用户亲手指定的。
      if (cues.isEmpty) {
        final ({String path, List<AudioCue> cues})? fromFolder =
            await _detectSubtitleFolderMatch(paths.videoPath, _activeBookUid);
        if (fromFolder != null) {
          cues = fromFolder.cues;
          externalSub = fromFolder.path;
        }
      }
      // ③ 还是空：别拿一个恢复不出任何内容的外挂源去挡住播放器的内封轨自动加载
      // （`VideoPlayerController.load` 只在「无外挂路径 + 无 cue」时才后台抽内封文本轨）。
      // 只影响本次加载，**不回写 DB**——用户选过的源仍在库里，下次仍会先试它。
      if (cues.isEmpty &&
          SubtitleTrackRef.parse(externalSub) is! SubtitleTrackEmbedded) {
        externalSub = null;
      }
    }
    if (!session.isCurrent) return;
    await _applyLoad(
      session: session,
      restores: session.restoreTracks(),
      videoPath: paths.videoPath,
      cues: cues,
      title: row.title,
      initialPositionMs:
          widget.sourceReview?.startMs ??
          widget.initialCueStartMs ??
          row.lastPositionMs,
      startIntent:
          widget.sourceReview?.startMs == null &&
              widget.initialCueStartMs == null
          ? widget.initialEpisodeIntent
          : EpisodeStartIntent.explicitCue,
      externalSubtitlePath: externalSub,
      renderGraphicStreamIndex: graphicStreamIndex,
    );
  }

  /// 恢复本视频行自己持久化的字幕源 [persisted]：在 [videoPath] 的可用字幕源里用
  /// [SubtitleSource.matchesPersisted] 精确匹配同一源并加载 cue。
  ///
  /// 只服务「同一视频恢复同一选择」；本行没有选择时沿用兄弟集的选择走
  /// [_restoreInheritedSubtitle]（按描述匹配，BUG-5464），两者不混用。
  ///
  /// 返回所选源的「实际持久化值 + 解析出的 cue」；无匹配 / 解析空 cue 返回 null
  /// （调用方退默认 sidecar）。返回的 persisted 用作 [_applyLoad] 的
  /// externalSubtitlePath（内嵌源也走 `embedded:<n>` 字符串，与既有约定一致）。
  Future<({String persisted, List<AudioCue> cues, int? graphicStreamIndex})?>
  _restorePersistedSubtitle({
    required String videoPath,
    required String? persisted,
  }) async {
    if (persisted == null || persisted.isEmpty) return null;

    // BUG-132: 用户手动导入 / Jimaku 下载的外挂字幕被拷到 `<appDocs>/video_subtitles/`，
    // **不在剧集目录里**，而 [listAllSubtitleSources] 只扫视频同目录 + 内封轨 → 重进时
    // 匹配不到，导致「退出后字幕又要重新导入」。这类源的持久化值就是它自己的绝对路径
    // ——只要文件还在磁盘上就按路径直接加载，无需经 listAllSubtitleSources 的同目录
    // 枚举。有 cue 缓存的单视频已由 `_loadSingle` 的 loadCues 命中、走不到这里；本捷径
    // 主要救合集里的一集（只存源指针不存 cue）。这里恢复的是**本行自己**的选择，同一
    // 视频本就该恢复同一档；别的集的导入档不会经这里搬过来（BUG-165，见
    // [inheritedSubtitleIntent]）。
    if (SubtitleTrackRef.parse(persisted) case SubtitleTrackFile(
      :final String path,
      hasParseableExtension: true,
    ) when await File(path).exists()) {
      final SubtitleSource external = SubtitleSource.external(
        externalPath: path,
        label: p.basename(path),
      );
      final List<AudioCue> cues = await _loadCuesForSourceInLoad(
        external,
        videoPath,
      );
      if (cues.isNotEmpty) {
        return (
          persisted: external.toPersistedValue(),
          cues: cues,
          graphicStreamIndex: null,
        );
      }
      // 文件在但解析空（坏字幕）：落回下面的同目录枚举，别让一个坏导入挡住别的源。
    }

    final List<SubtitleSource> sources = await listAllSubtitleSources(
      videoPath,
      langCode: _subtitleLanguageTag,
    );
    if (sources.isEmpty) return null;

    final SubtitleSource? chosen = _firstMatching(sources, persisted);
    if (chosen == null) return null;
    return _loadChosenSubtitleForLoad(chosen, videoPath);
  }

  /// 载入链上（[_restorePersistedSubtitle] / [_restoreInheritedSubtitle]）解析一个字幕源。外挂档经
  /// [_readSubtitleTextForLoad] 只读一次盘，同一份字节顺手判「是不是对齐产物」留给
  /// 本次载入的对齐检查（[_loadAlignmentHint]），[_applyLoad] 不再把刚解析过的字幕
  /// 整份重读一遍；内嵌轨照旧走缓存 / 抽取。
  Future<List<AudioCue>> _loadCuesForSourceInLoad(
    SubtitleSource source,
    String videoPath,
  ) async {
    final String? externalPath = source.isEmbedded ? null : source.externalPath;
    if (externalPath == null) {
      return loadCuesForSource(
        source,
        videoPath,
        _activeBookUid,
        cancel: _embeddedSubtitleExtractCancelFor(videoPath),
      );
    }
    final SubtitleCueLoadResult result = await loadExternalSubtitleCueResult(
      externalPath,
      _activeBookUid,
      contentReader: (File file) => _readSubtitleTextForLoad(file.path),
    );
    return result.cues;
  }

  /// 字幕菜单来源：保留当前视频枚举结果，再只补入「当前视频已持久化」的导入字幕。
  ///
  /// BUG-2094：主字幕与副字幕**两条**持久化指针都要补——只被选作副字幕的导入档否则
  /// 在重开视频后从列表里消失（画面还在显示它）。
  Future<List<SubtitleSource>> _subtitleSourcesForMenu({
    required String videoPath,
    required String? currentSubtitleSource,
    required List<AudioCue> currentCues,
    required String? currentSecondarySubtitleSource,
    required List<AudioCue> currentSecondaryCues,
  }) async {
    final String bookUid = _activeBookUid;
    final VideoPlayerController? controller = _controller;
    final bool disc = controller?.isBlurayNavigationSession == true;
    final String? savedPrimary = disc
        ? localSubtitleSourceText(_bookRow?.subtitleSource)
        : null;
    final String? savedSecondary = disc
        ? localSubtitleSourceText(
            (await _playbackSettings.row(bookUid))?.secondarySubtitle,
          )
        : null;
    final List<SubtitleSource> sources =
        controller?.isBlurayNavigationSession == true
        ? await controller!.discSubtitleSources(langCode: _subtitleLanguageTag)
        : await listAllSubtitleSources(
            videoPath,
            langCode: _subtitleLanguageTag,
          );
    final List<SubtitleSource> activeSources =
        await includeCurrentPersistedSubtitleForMenu(
          sources,
          videoPath: videoPath,
          bookUid: bookUid,
          currentSubtitleSource: currentSubtitleSource,
          currentCues: currentCues,
          currentSecondarySubtitleSource: currentSecondarySubtitleSource,
          currentSecondaryCues: currentSecondaryCues,
        );
    if (!disc) return activeSources;
    // Persisted external files remain selectable candidates without becoming
    // active or overriding the subtitle chosen by the authored menu.
    return includeCurrentPersistedSubtitleForMenu(
      activeSources,
      videoPath: videoPath,
      bookUid: bookUid,
      currentSubtitleSource: savedPrimary,
      currentCues: const <AudioCue>[],
      currentSecondarySubtitleSource: savedSecondary,
      currentSecondaryCues: const <AudioCue>[],
    );
  }

  /// 在 [sources] 中找第一个 [matchesPersisted] 命中的源（精确恢复用）。
  SubtitleSource? _firstMatching(
    List<SubtitleSource> sources,
    String persisted,
  ) {
    for (final SubtitleSource s in sources) {
      if (s.matchesPersisted(persisted)) return s;
    }
    return null;
  }

  /// BUG-5464：本行没有字幕选择时，把同合集兄弟集最近一次的选择 [intent]（已排除
  /// [InheritSubtitleOff]，关闭由 [_loadSingle] 直接处理）翻译到本集 [videoPath] 上并加载。
  ///
  /// 内封轨要先知道它在兄弟集里是什么（语言 + 轨标题），故与本集枚举并发读一次兄弟集
  /// 视频的轨表，再由 [resolveInheritedSubtitleSource] 按描述挑本集的轨；sidecar 按去掉
  /// 视频主名后的后缀挑本集的同名字幕。没有对应的源返回 null，调用方照常往下兜底。
  Future<({String persisted, List<AudioCue> cues, int? graphicStreamIndex})?>
  _restoreInheritedSubtitle({
    required String videoPath,
    required InheritedSubtitleIntent intent,
  }) async {
    final (
      SubtitleSourceListing listing,
      List<EmbeddedSubtitleTrack> previousEmbeddedTracks,
    ) = await (
      listAllSubtitleSourcesWithDiagnostics(
        videoPath,
        langCode: _subtitleLanguageTag,
      ),
      switch (intent) {
        InheritEmbeddedSubtitle(:final String previousVideoPath) =>
          listEmbeddedSubtitleTracks(previousVideoPath),
        _ => Future<List<EmbeddedSubtitleTrack>>.value(
          const <EmbeddedSubtitleTrack>[],
        ),
      },
    ).wait;
    final SubtitleSource? chosen = resolveInheritedSubtitleSource(
      intent: intent,
      previousEmbeddedTracks: previousEmbeddedTracks,
      videoPath: videoPath,
      listing: listing,
    );
    if (chosen == null) return null;
    return _loadChosenSubtitleForLoad(chosen, videoPath);
  }

  /// 载入链上加载已选定的字幕源 [chosen]（[_restorePersistedSubtitle] /
  /// [_restoreInheritedSubtitle] 共用）。
  ///
  /// 图形内封轨（PGS 等位图）无文本 cue：返回 graphicStreamIndex，让 [_applyLoad]
  /// 经 libmpv 画面渲染恢复（不走 loadCues→空→误退 sidecar）（BUG-122）。文本源解析
  /// 出空 cue 返回 null。
  Future<({String persisted, List<AudioCue> cues, int? graphicStreamIndex})?>
  _loadChosenSubtitleForLoad(SubtitleSource chosen, String videoPath) async {
    if (chosen.isGraphicEmbedded) {
      return (
        persisted: chosen.toPersistedValue(),
        cues: const <AudioCue>[],
        graphicStreamIndex: chosen.streamIndex,
      );
    }
    final List<AudioCue> cues = await _loadCuesForSourceInLoad(
      chosen,
      videoPath,
    );
    if (cues.isEmpty) return null;
    return (
      persisted: chosen.toPersistedValue(),
      cues: cues,
      graphicStreamIndex: null,
    );
  }

  /// 若 [source] 是仍在磁盘上的**外挂文本字幕档案**（.srt/.ass/.ssa/.vtt），返回其路径供
  /// 重解析拿回样式 markup（TODO-1246）；否则返回 null：内嵌轨（`embedded:<n>` 无扩展名，
  /// [subtitleFormatForPath] 判 null）、关闭哨兵、`null`/空、或档案已不在磁盘上（重解析无源）。
  /// 内嵌轨不在此重解析（避免 BUG-081 关注的 ffmpeg 重抽取），保留 DB 缓存 cue。
  ///
  /// async：档案常是视频同目录 sidecar，视频在网络盘上时同步 stat 会冻结 UI isolate
  /// （BUG-3756）。
  Future<String?> _rehydratableExternalSubtitlePath(String? source) async {
    if (SubtitleTrackRef.parse(source) case SubtitleTrackFile(
      :final String path,
      hasParseableExtension: true,
    ) when await File(path).exists()) {
      return path;
    }
    return null;
  }

  /// 探测视频同目录 sidecar 字幕并解析为 cue（无则 null）。
  ///
  /// 按本视频的目标语言 [_subtitleLanguageTag] 挑（规则见 `rankSidecarSubtitles`：
  /// 语言对上的标记版 > 无标记；中文按繁 / 简）；语言链全空、而带标记的字幕混着几种
  /// 语言时，退用音轨语言再挑一次。按扩展名路由统一字幕 parser。IO + 解析失败静默返回
  /// null。
  Future<({String path, List<AudioCue> cues})?> _detectSidecar(
    String videoPath,
    String bookUid,
  ) async {
    final String? sidecarPath = await findSidecarSubtitle(
      videoPath,
      langCode: _subtitleLanguageTag,
      fallbackLanguage: () async {
        final EmbeddedSubtitleTrackProbeResult probe =
            await probeEmbeddedSubtitleTracks(videoPath);
        return resolveEmbeddedAudioLanguageTarget(
              audioTracks: probe.audioTracks,
              fallbackLanguages: probe.audioLanguages,
              preferredAudioTrackId: _currentAudioTrackId,
            )?.tag ??
            '';
      },
    );
    if (sidecarPath == null) return null;
    try {
      final SubtitleFormat? format = subtitleFormatForPath(sidecarPath);
      if (format == null) return null;
      final String text = await _readSubtitleTextForLoad(sidecarPath);
      final List<AudioCue> cues = await parseSubtitleContentAsync(
        format,
        content: text,
        bookUid: bookUid,
      );
      if (cues.isEmpty) return null;
      return (path: sidecarPath, cues: cues);
    } on Exception catch (e) {
      debugPrint('[VideoFushiPage] sidecar parse failed: $e');
      return null;
    }
  }

  /// 反馈 0PZAhFd1RO：本系列（[videoSubtitleFolderSeriesKey]）记住了字幕文件夹时，在
  /// 里面按集号认领 [videoPath] 这一集的字幕并解析为 cue。没记文件夹、认不出 / 找不到 /
  /// 分不出唯一一份、或解析为空时返回 null（调用方继续往下兜底，用户可手选）。
  Future<({String path, List<AudioCue> cues})?> _detectSubtitleFolderMatch(
    String videoPath,
    String bookUid,
  ) async {
    final VideoSubtitleFolder? folder = appModel.prefsRepo.videoSubtitleFolder(
      _subtitleFolderSeriesKey(videoPath),
    );
    if (folder == null) return null;
    final SubtitleDirectoryMatch? match = await _matchSubtitleFolder(
      folder,
      videoPath,
    );
    final String? name = match?.fileName;
    if (name == null) return null;
    final String path = p.join(folder.directory, name);
    final List<AudioCue> cues = await _loadExternalSubtitleCues(path, bookUid);
    if (cues.isEmpty) return null;
    return (path: path, cues: cues);
  }

  ///
  /// [primeAlignment]：本次载入链上的读（[_loadSingle]），顺手把对齐判定留给
  /// [_loadAlignmentHint]。
  Future<List<AudioCue>> _loadExternalSubtitleCues(
    String path,
    String bookUid, {
    bool primeAlignment = false,
  }) async {
    try {
      final SubtitleFormat? format = subtitleFormatForPath(path);
      if (format == null) return const <AudioCue>[];
      final String text = primeAlignment
          ? await _readSubtitleTextForLoad(path)
          : await readTextWithEncoding(File(path));
      return await parseSubtitleContentAsync(
        format,
        content: text,
        bookUid: bookUid,
      );
    } on Exception catch (e) {
      debugPrint('[VideoFushiPage] external subtitle parse failed: $e');
      return const <AudioCue>[];
    }
  }

  /// 载入链上读一份字幕文本：只读一次盘，同一份字节一边解码、一边（并行）判
  /// 「是不是对齐产物」，结果留给本次载入的对齐检查（[_loadAlignmentHint]）。
  Future<String> _readSubtitleTextForLoad(String path) async {
    final Uint8List bytes = await File(path).readAsBytes();
    _loadAlignmentHint = (
      path: path,
      aligned: isSubtitleAlignmentProductBytes(bytes),
    );
    return decodeTextBytes(bytes);
  }

  /// 共享 load 装配：复用或新建 controller，载入视频 + cue，挂位置持久化回调。
  /// 流请求的防盗链 header（Referer/User-Agent 等）。远端 client 具备
  /// [RemoteVideoStreamHeaders] 能力（粘贴 URL 流 / 视频源扩展）时取其当前流的
  /// [RemoteVideoStreamHeaders.httpHeaderFields]；其它远端/本地播放恒返回空 map
  /// （[applyHttpHeaderFieldsToPlayer] 据此 no-op，既有播放路径零影响）。
  Map<String, String> get _streamHttpHeaderFields {
    return _backend.capability<RemoteVideoStreamHeaders>()?.httpHeaderFields ??
        const <String, String>{};
  }

  Future<void> _applyLoad({
    // 这次载入属于哪一程起播：起播入口传自己开的那一程（[VideoEpisodeSlot.open]），
    // 同一集内的重载（切画质档 / 回退线路）传当前一程。
    required VideoEpisodeSession session,
    // 这次载入的起播恢复票：[cues] / [externalSubtitlePath] / [renderGraphicStreamIndex]、
    // 控制器自动挑的轨、副字幕恢复都凭它。[preserveSubtitles] 时不恢复，为 null。
    required VideoTrackRestores? restores,
    required String? videoPath,
    String? mediaUri,
    required List<AudioCue> cues,
    required String title,
    required int initialPositionMs,
    required EpisodeStartIntent startIntent,
    String? externalSubtitlePath,
    // 恢复的主字幕的选择态编码；null = 就是 [externalSubtitlePath]。
    String? restoredSubtitleSource,
    int? renderGraphicStreamIndex,
    // TODO-1280：YouTube 分离流的 audio-only 流 URL，透传给 controller.load 在 seek/play 之前
    // 外挂（null=无分离音轨）。
    String? externalAudioTrackUrl,
    // 可选外挂音轨（见 [VideoPlayerController.load] 的同名参数）。
    List<RemoteVideoExternalAudioTrack> externalAudioTracks =
        const <RemoteVideoExternalAudioTrack>[],
    // TODO-1158：常规载入（新视频/换集）默认探测 HLS master 画质档；画质切档自身的
    // 重载传 false，避免用 variant（media playlist）URL 重探测把档位列表清空。
    bool detectHls = true,
    // 打开前按锁定的画质档选好的档位（[_bindLockedQuality]），随新流一起绑进本集状态。
    StreamQualityBinding quality = StreamQualityBinding.auto,
    // 互联 host 的蓝光标题段表（见 [VideoPlayerController.load] 的同名参数）。
    BlurayRemoteTitle? remoteDiscTitle,
    // 开盘前检查刚验证过的 BD-J Java 目录（见 [VideoPlayerController.load] 的同名参数）。
    String? verifiedBlurayJavaHome,
    // 同一集断流静默热恢复：不抢焦点、不重拉弹幕/聊天/收藏/OP-ED 等换集副作用。
    bool silentRecovery = false,
    // 保留控制器当前已加载的主/副字幕（避免重复下载、解析与字幕闪烁）。
    bool preserveSubtitles = false,
  }) async {
    assert(
      !preserveSubtitles || (externalSubtitlePath == null && cues.isEmpty),
      'preserveSubtitles keeps the loaded subtitle; there is none to apply',
    );
    assert(
      preserveSubtitles == (restores == null),
      'a load either restores subtitles under its tickets or keeps the loaded',
    );
    if (_controller != null) session.state.beginStreamSwap();
    // 流式原盘会话的盘源（见 [VideoPlayerController.load] 的同名参数）：流式原盘才有。
    final RemoteDiscMenuSource? remoteDisc = _driver.discSource;
    _debugLastLoadSubtitle = (
      source: externalSubtitlePath,
      cueCount: cues.length,
    );
    assert(() {
      _debugStreamLoads.add((
        mediaUri: mediaUri,
        audioUrl: externalAudioTrackUrl,
        positionMs: initialPositionMs,
      ));
      return true;
    }());
    // 常规载入换了一条流（含同一集断流热恢复）：画质档 / 外挂音轨全部改绑新流，旧流的
    // 地址不再留给画质菜单（见 [VideoEpisodeState.bindStream]）。切档重载
    // （detectHls=false）是在同一条流里换档，自己就从这份状态里取。
    if (detectHls) {
      session.state.bindStream(
        externalAudioTracks: externalAudioTracks,
        quality: quality,
      );
    }
    // 载入途中用户换了集 / 重新起播，或在同一集里又发起了一次载入（断流恢复途中切档），
    // 这一程就作废：失败不置页面失败态、成功也不写页面状态，新的一程接管（BUG-4997）。
    // 只问「还是不是这一集」不够：恢复那次晚一步交给播放器，就会盖掉用户刚选的档
    // （BUG-6968）。
    final VideoEpisodeTask loadSeq = session.beginTask(
      VideoEpisodeTaskKind.streamLoad,
    );
    _unregisterVideoRemote();
    // 新一次载入作废上一次的网络流「没打开」判定（换集 / 重试共用同一 controller，
    // 旧定时器不得给新一程判死）。
    _networkOpenDiagnoseTimer?.cancel();
    _networkOpenDiagnoseTimer = null;
    // The locator describes exact bytes, not merely a same-named library row.
    // Manual cross-episode navigation retains the session, without reusing the
    // original episode's locator or fingerprint for the newly selected file.
    // 远端条目（互联 host）的字节在 host 上，本机没有文件可比指纹：回跳前已由 host
    // 对原文件算指纹核验过，不在这里按本地指纹判死（[_VideoPlaybackDriver.verifiesSourceFingerprint]）。
    final CardSourceLink? source = _driver.verifiesSourceFingerprint
        ? widget.sourceReview
        : null;
    // 无指纹的链接是在线内容身份（BUG-3490），身份由库 uid 担保。
    if (source != null && source.fingerprint != null) {
      bool matches = false;
      try {
        matches =
            VideoSourceFingerprint.isLocalPath(videoPath) &&
            source.fingerprint != null &&
            await libraryVideoFullHash(
                  appModel.database,
                  bookUid: source.uid,
                  path: videoPath!,
                ) ==
                source.fingerprint;
      } on Object catch (error, stack) {
        ErrorLogService.instance.log('video.sourceFingerprint', error, stack);
      }
      if (!mounted) return;
      if (!matches) {
        session.state.endStreamSwap(opened: false);
        setState(() {
          _failed = true;
          _failReason = t.card_source_review_fingerprint_mismatch;
        });
        return;
      }
    }
    // TODO-897：本地视频资源缺失（被移动 / 删除 / 所在盘未挂载）前置短路。
    // libmpv 对失效本地路径静默失败（不抛、不回调），下面的 try/catch 与页级
    // spinner 都救不了→media_kit 自带缓冲圈无限转。故在 controller.load 之前判定：
    // 缺失则不 load，置缺失态（[_buildScaffold] 在转圈判据前短路）+ 弹中性对话框。
    // 远端 / 流（videoPath==null 或 http(s) URL）天然豁免（见 video_resource_check）。
    if (await isLocalVideoResourceMissing(videoPath)) {
      debugPrint('[VideoFushiPage] local video resource missing: $videoPath');
      if (!mounted) return;
      session.state.endStreamSwap(opened: false);
      setState(() {
        _failed = false;
        _failureHealsOnOpen = false;
        _failReason = null;
        _failTorrentVideo = null;
        _missingResource = true;
        _missingRow = _bookRow;
        _title = title;
        _titleNotifier.value = title;
      });
      // 已归档：原件是用户有意删的，不是异常，不弹缺失对话框（正文已说明）。
      if (!_missingIsArchived) await _promptMissingResource(title);
      return;
    }
    // TODO-1276：首开（此前无 controller）才把页级加载态保持到首帧就绪，杜绝与
    // media_kit 缓冲圈接力成「转两次圈」；换集复用同一 controller 不改动
    // [_videoReadyToShow]（维持既有行为、不碰全屏路由复用的同一实例，BUG-120/121）。
    final bool isInitialVideoOpen = _controller == null;
    final VideoPlayerController controller =
        _controller ?? debugVideoPlayerControllerFactory();
    // HDR 输出模式交给控制器。
    controller.configureHdrOutput(mode: _videoHdrOutputMode);
    controller.setSourceDolbyVisionHint(
      _driver.requiresDolbyVisionReshape(session),
    );
    // BUG-772：首开新建的在途 controller 登记进字段，让页面 dispose 能主动取消它。
    // 换集复用同一 _controller 时不设，避免误 dispose 正在用的实例。
    if (isInitialVideoOpen) _pendingController = controller;
    // 本程作废 / 失败时撤掉自己首开新建的控制器：只清**自己**的在途登记——两程首开
    // 交叠时后一程已把 [_pendingController] 换成它自己的实例，不能被前一程清掉。
    void releaseOwnInitialController() {
      if (!isInitialVideoOpen || identical(controller, _controller)) return;
      if (identical(_pendingController, controller)) _pendingController = null;
      controller.dispose();
    }

    // 「当前主字幕是不是对齐产物」的检查先起跑，与下面的着色器 / 脚本目录 IO 和
    // controller.load 并行，load 之后再按结果调轴（video-20：原先在 load 之后串行读）。
    final _SubtitleAlignmentCheck alignmentCheck =
        _startPrimarySubtitleAlignmentCheck(
          (restores?.primary.yieldsToUser ?? false
                  ? null
                  : externalSubtitlePath) ??
              _currentSubtitleSource,
        );
    final String mpvConfigPref = appModel.prefsRepo.videoMpvConfig;
    final String shadersPref = appModel.prefsRepo.videoShadersEnabled;
    final VideoMpvConfig mpvConfig = VideoMpvConfig.decode(mpvConfigPref);
    // 解析启用的 mpv 着色器为绝对路径（桌面 libmpv 生效，移动端最终静默）。
    // 「画质增强」主开关关闭时保留持久化勾选，但运行时旁路所有 shader。
    final List<String> shaderPaths = mpvConfig.highQuality
        ? await resolveEnabledShaderPaths(decodeEnabledShaders(shadersPref))
        : const <String>[];
    // 装载 mpv_scripts 目录全部 Lua 脚本（目录即开关，对齐 mpv `scripts/`；每 Player
    // 实例幂等，见 video_lua_script_manager.dart）。
    final List<String> luaScriptPaths = await listLuaScriptPaths();
    // 上面两次 await 期间用户可能又换了集：作废的一程绝不能再发起 load——它会让控制器的
    // loadToken 前进，反过来把新一集正在进行的 load 判成过期（BUG-4997）。
    if (!loadSeq.isCurrent || !mounted) {
      releaseOwnInitialController();
      return;
    }
    controller.setOnCompleted(_handlePlaybackCompleted);
    // 按住期间用户自己起播 = 接管播放：之后再暂停就是他自己停的，收起查词不续播。
    controller.onUserPlaybackStart = _playbackHolds.surrender;
    // TODO-1119 / BUG-545：Windows 高显卡占用黑屏闪烁运行时提示。仅 Windows 挂回调
    // （其它平台 null＝控制器完全不采样，零开销）；判定持续迟帧后弹一次可关闭提示条。
    controller.onSuspectedBlackFlicker = Platform.isWindows
        ? _handleSuspectedBlackFlicker
        : null;
    // BUG-2441：libmpv 层错误的唯一 UI 通道。此前无人订阅 `player.stream.error`，
    // 媒体打不开时页面只会黑屏 + 00:00，用户与日志两头都拿不到任何线索。
    _lastPlaybackErrorMessage = null;
    controller.onPlaybackError = _handlePlaybackError;
    // 反馈 s3sOy3sD1J：分离音轨被拒（YouTube 403）→ 回退到自带音轨的流或明确提示无声。
    controller.onExternalAudioTrackFailed = _handleExternalAudioTrackFailed;
    controller.setBilingualSplit(_preferredBilingualSplit);
    controller.onCuesReplaced = (List<AudioCue> cues) {
      // 换上了一份新字幕（换集 / 重载 / 换源）：按此刻的「视频 + 字幕源」重读手改
      // 覆盖。字幕源指针常在 setCues 之后才写，那次写入会再触发一次，序号只认最后一次。
      _bindSubtitleCueLayer(controller);
      unawaited(_reloadSubtitleCueOverrides());
    };
    controller.onEmbeddedSubtitleAutoLoadPending =
        _handleEmbeddedSubtitleAutoLoadPending;
    controller.onEmbeddedSubtitleAutoLoadLive =
        _handleEmbeddedSubtitleAutoLoadLive;
    // TODO-1213：进入「正在缓冲…」阶段——网络流 controller.load 内部连接 + 缓冲最久，
    // 页级 spinner 期间显阶段文案而非裸转圈。纯 UI 状态，不改 load 时序。
    _setLoadingPhase(_VideoLoadPhase.buffering);
    // 从这里起播放器才真正换成这一档：之后「打不开 / 断了 / 在播」都记在它头上。位置写入
    // 在同一刻换成这条流的：控制器在 load 返回之前就起了位置节拍，等收尾再换，新流的头几拍
    // 会走上一条流的闭包（给上一档记「在播」）。旧流的节拍到不了新闭包：load 第一句就让它
    // 过期，新媒体确实打开之前不写位置。
    final LoadedVideoQuality? loadedQuality = session.state.markQualityLoaded();
    controller.onPositionWrite = _positionWriterFor(session, loadedQuality);
    final bool wasSecondaryPlayerDecoded =
        controller.isSecondaryPlayerDecodedTextSubtitleActive;
    final String? secondarySourceAtLoad = _currentSecondarySubtitleSource;
    try {
      await controller.load(
        openBlurayMenu: widget.openBlurayMenu,
        bookUid: _activeBookUid,
        videoFile: videoPath == null ? null : File(videoPath),
        mediaUri: mediaUri,
        cues: cues,
        initialPositionMs: initialPositionMs,
        startIntent: startIntent,
        resumeMode: appModel.prefsRepo.videoResumeMode,
        initialSpeed: _playbackSpeed,
        initialVolume: _playbackVolume,
        externalSubtitlePath: externalSubtitlePath,
        // TODO-818：externalSubtitlePath 为「显式关闭」哨兵时，禁止 controller 后台
        // 自动抽取内嵌文本轨成 cue（否则关了字幕重启又被内嵌轨自动选上）。
        subtitleExplicitlyOff:
            SubtitleTrackRef.parse(externalSubtitlePath) is SubtitleTrackOff,
        renderGraphicStreamIndex: renderGraphicStreamIndex,
        shaderPaths: shaderPaths,
        luaScriptPaths: luaScriptPaths,
        mpvConfig: mpvConfig,
        httpHeaderFields: _streamHttpHeaderFields,
        autoPlay: !_sourceReviewActive,
        externalAudioTrackUrl: externalAudioTrackUrl,
        externalAudioTracks: externalAudioTracks,
        remoteDiscTitle: remoteDiscTitle,
        remoteDisc: remoteDisc,
        verifiedBlurayJavaHome: verifiedBlurayJavaHome,
        onEmbeddedSubtitleAutoLoad:
            (DefaultEmbeddedSubtitleLoadResult result) =>
                _handleEmbeddedSubtitleAutoLoad(result, restores: restores),
        preferredSubtitleLanguages: parseSubtitleLanguagePreferences(
          appModel.prefsRepo.videoSubtitlePreferredLanguages,
        ),
        subtitleLanguageTag: _subtitleLanguageTag,
        preferredAudioTrackId: _currentAudioTrackId,
        preserveSubtitlesForSameMedia: preserveSubtitles,
        subtitleRestore: restores == null
            ? null
            : (primary: restores.primary, secondary: restores.secondary),
      );
    } on Exception catch (e, stack) {
      debugPrint('[VideoFushiPage] video load failed: $e\n$stack');
      ErrorLogService.instance.log('VideoFushi.load', e, stack);
      releaseOwnInitialController(); // BUG-772：在途结束（失败），清标记
      if (mounted && loadSeq.isCurrent) {
        session.state.endStreamSwap(opened: false);
        setState(() {
          _failed = true;
          _failureHealsOnOpen = false;
          _failReason = _describeLoadFailure(e);
        });
      }
      return;
    }
    if (!loadSeq.isCurrent) {
      // 作废的一程：控制器已被新一程的 load 接管（loadToken 前进，本程 load 静默返回），
      // 这里再写音量 / 制卡源 / 标题 / 字幕选择态都会盖掉新一集的。
      releaseOwnInitialController();
      return;
    }
    _syncVolumeDisplay(controller.volume);
    // BUG-2032：随包 libmpv 有没有编 Lua 是按平台固定的二进制事实，探到就落 pref，
    // 让全局设置页（无播放器）也能如实说明脚本开关在本平台是否可用。
    if (controller.luaCapability != MpvLuaCapability.unknown) {
      unawaited(
        appModel.prefsRepo.setVideoMpvLuaCapability(controller.luaCapability),
      );
    }
    // TODO-1000：远端/流视频（videoPath==null）把制卡抽取源设为可 seek 的流 URL，使
    // ImmersionMiningEngine 能从流 URL 按时间戳裁 GIF/音频（本地视频仍用 videoPath）。
    // 覆盖是幂等的：本地/空时清除，避免换片残留上一条流 URL。
    // 远端蓝光标题的 [mediaUri] 是 `edl://`，ffmpeg 打不开：不设成制卡源（host 给了
    // 低清制卡流时远端载入路径会再覆盖成它）。
    controller.setMiningSourceOverride(
      videoPath == null && remoteDiscTitle == null && remoteDisc == null
          ? mediaUri
          : null,
    );
    // TODO-1158：探测当前流是否为 HLS master（多档画质），填充画质菜单。仅常规载入
    // 触发（画质切档的重载 detectHls=false）；网络 .m3u8 直链才 fetch，best-effort。
    if (detectHls && !quality.hlsProbed) {
      unawaited(_detectHlsVariantsForLoad(mediaUri));
    }
    // 当前主字幕是对齐产物时调轴归零（换集 / 首开都按本次实际选中的档算）。
    await _applyPrimarySubtitleAlignment(alignmentCheck);
    // 应用持久化的音画延迟（换集复用同一值；load 不重置 delay）。
    controller.setDelayMs(_delayMs);
    // TODO-2837：副字幕独立调轴同步应用（null = 跟随主字幕，controller 侧回退）。
    controller.setSecondaryDelayMs(_secondaryDelayMs);
    if (!mounted || !loadSeq.isCurrent) {
      releaseOwnInitialController(); // BUG-772：在途结束（页已卸载 / 本程作废），清标记
      return;
    }
    controller.removeListener(_syncWindowAspectRatioLock);
    controller.addListener(_syncWindowAspectRatioLock);
    controller.dolbyVisionColorsUnsupportedNotifier
      ..removeListener(_onDolbyVisionColorsUnsupportedChanged)
      ..addListener(_onDolbyVisionColorsUnsupportedChanged);
    controller.removeListener(_onDiscNavigationChanged);
    controller.addListener(_onDiscNavigationChanged);
    // 按来源挂的监听（远端流：暂停 / 继续即时上报；原盘：反复缓冲提示）先摘后挂。
    controller.removeListener(_syncRemotePlaybackPausedState);
    controller.removeListener(_onRemoteDiscBufferingChanged);
    _driver.attachPlaybackListeners(controller);
    _attachControllerChapterListener(controller);
    // 「跳转回退」旁听进度条落点（jump_history.part.dart）。
    _attachVideoJumpHistory(controller);
    // 标题先推给响应式 notifier，让全屏路由顶栏（不随页面 setState 重建）也跟上（BUG-120）。
    _titleNotifier.value = title;
    // 音量控件显示真相源对齐 controller 实际音量（换集复用同一 controller，TODO-377/438）。
    _syncVolumeDisplay(controller.volume);
    final bool clipExportSourceChanged = _currentVideoPath != videoPath;
    // 换了视频源（换集 / 换片）：上一个视频的图形字幕整轨转文字已经作废（结果按
    // isCurrent 丢弃），强杀它在途的抽轨 ffmpeg——否则它在后台把旧文件整个读完，
    // 进度卡与「一次只跑一轨」的闸门一直挂在新视频上。
    if (clipExportSourceChanged) _cancelGraphicSubtitleOcr();
    // 同理撤掉旧视频的内封文本字幕抽取（BUG-4838）；新当前集（可能正是预热过的
    // 下一集）的那份保留。
    if (clipExportSourceChanged) _cancelEmbeddedSubtitleExtracts(videoPath);
    setState(() {
      if (clipExportSourceChanged) _clearClipExportState();
      _controller = controller;
      _pendingController = null; // BUG-772：首开成功，清在途标记（防 dispose 误取消）
      _hasChapters = controller.chapters.isNotEmpty;
      _title = title;
      _failed = false;
      _failureHealsOnOpen = false;
      _failReason = null;
      _failTorrentVideo = null;
      _missingResource = false;
      _missingRow = null;
      _currentVideoPath = videoPath;
      // BUG-939：换了视频源（含换集）→ 上一视频的字幕轨枚举缓存作废，清空并复位加载态
      // + 缓存 key，避免面板停留在「字幕」分类时残留上一集的字幕轨行，下次打开按新路径重枚举。
      if (clipExportSourceChanged) {
        _subtitleMenuSources = const <SubtitleSource>[];
        _subtitleMenuLoading = false;
        _subtitleMenuSourcesPath = null;
        // BUG-1861：导入档登记同样按视频源作用域，换源一并清空（换集后上一集下载的
        // 档案不该继续挂在新集的字幕轨列表里）。
        session.state.importedSubtitleSources = const <SubtitleSource>[];
      }
      // externalSubtitlePath 即持久化值：外挂路径 / `embedded:<n>` / `off:`（显式关闭
      // 哨兵，TODO-818）都按原样写进 _currentSubtitleSource 供菜单高亮。内嵌自动加载
      // （externalSubtitlePath==null）时当前选中由 _currentSubtitleSource 保留（菜单
      // 切换时再写）。
      // 只在槽里仍是这次恢复的字幕时写：载入途中用户的选择占了槽，选择态已是他的。
      if (restores?.primary.holds ?? false) {
        _currentSubtitleSource =
            restoredSubtitleSource ??
            externalSubtitlePath ??
            _currentSubtitleSource;
      }
      // 载入链上的对齐检查都已起跑：交还给读盘口径，之后的检查（对齐写盘、换源）
      // 不再沿用本次载入读到的字节。
      _loadAlignmentHint = null;
      // TODO-1276/1297：首开时页级加载态保持到「首帧解码出画且缓冲结束」
      // （[isReadyForFirstPaint]）再让位给 media_kit——快路径（本地文件 load 返回时
      // 常已出画且不缓冲）此处即 true、立即挂载 [Video]；慢路径（仍在缓冲 / 首帧未就绪）
      // 保持 false，由下面 [_armFirstFramePromotion] 的宽高 + 缓冲监听在真正就绪时翻真，
      // 杜绝「进度条已缓冲但还在加载」的 media_kit 第二个圈。换集（`!isInitialVideoOpen`）
      // 不改动，维持既有行为。
      if (isInitialVideoOpen) {
        _videoReadyToShow = controller.isReadyForFirstPaint;
      }
    });
    // 首开载入期间播放器还没挂上，偏好监听够不着它：其间变过就补下发一次。
    if (_prefs.videoMpvConfig != mpvConfigPref ||
        _prefs.videoShadersEnabled != shadersPref) {
      unawaited(_syncPlayerRenderPrefs());
    }
    session.state.endStreamSwap(opened: true);
    if (restores?.primary.yieldsToUser ?? true) {
      // 槽里的字幕（保留下来的，或用户在载入途中选的）跨过了这次换流：libmpv 的轨要接回。
      unawaited(_rebindPlayerPrimarySubtitle(controller, session));
    }
    _registerVideoRemote(controller);
    // BUG-839：快路径（本地文件 load 即出画）就绪后触发「换集保持全屏」的重进全屏
    // （仅 initialFullscreen 新页生效；慢路径由 [_promoteVideoReady] 触发）。
    if (isInitialVideoOpen && _videoReadyToShow) {
      _scheduleInitialFullscreenIfNeeded();
    }
    if (isInitialVideoOpen && !_videoReadyToShow) {
      // load() 已返回但首帧尚未解码出画：进入「准备」阶段，页级加载态保持到首帧
      // 就绪，而非立刻把画面让给 media_kit 触发第二个缓冲圈（TODO-1276）。
      _setLoadingPhase(_VideoLoadPhase.preparing);
      _armFirstFramePromotion(controller);
    } else if (!isInitialVideoOpen &&
        videoPath == null &&
        remoteDisc == null &&
        !controller.mediaOpened) {
      // 换集 / 重试 / 换档复用同一个控制器：首开那套「没打开就判失败、之后真打开再自愈」
      // 的看护在本函数开头已被撤掉（旧定时器不得给新一程判死），这里给新的一条网络流
      // 重新挂上——否则新一集的流打不开时只剩黑屏 00:00，既无原因也无重试（BUG-4997）。
      _armNetworkOpenDiagnosis(controller);
    }
    // 载入途中就报了打不开的频道：控制器到这里才归页面，补判一次。
    _failFastIfLiveChannelRefused();
    _syncControllerChapterAvailability(controller);
    if (!silentRecovery) {
      // TODO-669：建立 / 重置进度条 hover 缩略图预览（桌面本地文件实时取帧；远端流 /
      // 移动端降级）。在 _currentVideoPath 更新后调，按新路径绑离屏取帧器。
      _setupThumbnailPreview(videoPath);
      // 作品图谱 L2：按新源读 / 识别本集 OP / ED。
      _refreshThemeSongSpans(controller, videoPath);
      _focusOwnership.reclaimAfterFrame(FocusReclaimCause.contentReady);
      // BUG-370：视频就绪后重申沉浸隐藏系统栏（移动端）。沉浸模式在 initState 只申一次，
      // 而**远端视频**要先 await 网络流地址 + 下字幕才 load，controller 就绪得晚——若
      // immersiveSticky 在等待期被系统 / 用户触屏临时唤回导航栏，首个带进度条的帧会读到
      // 非零 MediaQuery.viewPadding.bottom（[_videoBottomSystemInset]），把进度条 / 字幕
      // 整体抬高（用户报「远端进度条偏高、字幕被顶高显大」；本地 load 快、过了这个窗口故
      // 正常）。在 controller 就绪即重隐导航栏，让 inset 回零、几何归位。对称惠及本地远端、
      // 不碰 BUG-184 的 inset 几何（导航栏真可见时进度条仍正确避让）。桌面 no-op。
      unawaited(_applyVideoImmersiveMode());
      _syncWindowAspectRatioLock();
      // 拍板台 P9AS-fvjJh：视频就绪时作品 uid 与画面尺寸都有了——记住的作品方向、
      // 「按视频比例」进入方向在这里落定。
      _syncVideoAspectRatio(controller);
      unawaited(_refreshRememberedOrientation());

      // 视频就绪后预热查词浮层（BUG-094）：seed 一个常驻隐藏热 WebView，全程复用，
      // 查词不再每次冷加载白屏。放成功分支（缺书/错误态不预热，无视频无需查词）。
      _seedWarmPopup();
      // TODO-301/BUG-264: fill the favorited-sentence cache once on video
      // open so the bottom subtitle overlay's favorite star
      // ([_isCueFavorited] reads [_favoritedVideoSentences]) shows for
      // already-favorited cues even before the subtitle list is ever opened.
      unawaited(_refreshFavoritedCueCache());
      if (videoPath != null && !controller.isBlurayNavigationSession) {
        // TODO-011: large REMUX containers can spend many seconds demuxing text
        // embedded subtitles on the first switch. Start the shared cache fill
        // only after playback has opened so UI/video startup is not blocked.
        unawaited(
          prewarmEmbeddedSubtitleCache(
            videoPath,
            cancel: _embeddedSubtitleExtractCancelFor(videoPath),
          ),
        );
        unawaited(_loadDanmakuForVideo(videoPath));
        // 视频内嵌字体（对齐 mpv）：抽 MKV attachment 字体注册进引擎，字幕按 ASS Fontname
        // 命中真实字体。仅本地 + 开「尊重 .ass 样式」时做；远端/无 ffmpeg/无附件静默降级。
        unawaited(_maybeLoadEmbeddedSubtitleFonts(videoPath));
      } else {
        unawaited(_loadDanmakuForVideo(null));
      }
      // YouTube 直播回放：探测聊天回放（有才出「聊天」按钮，拍板台 zTedU_pOQF）。
      unawaited(_loadLiveChatForCurrentVideo());
      _prewarmNextEpisodeSubtitleCache();
    }

    _onDiscNavigationChanged();
    _ensureWatchTracker(controller, title);
    _playAfterSourceReviewIfReady();
    unawaited(_restoreAudioTrack(controller));
    final VideoTrackRestore? secondaryRestore = restores?.secondary;
    if (secondaryRestore != null &&
        !secondaryRestore.isCurrent &&
        !secondaryRestore.yieldsToUser) {
      // 用户已在副字幕上开工、还没占槽：记住的那条不再恢复，不能还标着它。
      _rebuild(() => _currentSecondarySubtitleSource = null);
    }
    if (widget.initialRemoteFavorite != null &&
        !_initialRemoteFavoriteApplied) {
      _initialRemoteFavoriteApplied = true;
      await _restoreSecondarySubtitle(
        controller,
        session,
        restore: secondaryRestore,
      );
      if (mounted) {
        try {
          await _openRemoteVideoFavorite(widget.initialRemoteFavorite!);
        } on Exception catch (error, stack) {
          // 可预期的失败（歧义 / 字幕缺失 / 来源不可用）带自己的稳定码报回手机。
          if (error is VideoRemoteException) {
            appModel.syncHost.videoRemoteHost.reportError(
              error.code,
              reason: error.reason,
            );
          } else {
            _reportRemoteFavoriteUnavailable(
              FavoriteVideoOriginFailure.playbackFailed,
            );
          }
          ErrorLogService.instance.log(
            'VideoFushi.remoteFavorite',
            error,
            stack,
          );
        }
      }
    } else if (secondaryRestore != null && !secondaryRestore.yieldsToUser) {
      unawaited(
        _restoreOrDefaultSecondarySubtitle(
          controller,
          session,
          restore: secondaryRestore,
        ),
      );
    } else if (wasSecondaryPlayerDecoded ||
        _currentSecondarySubtitleSource != secondarySourceAtLoad) {
      // 副字幕留在控制器里；libmpv 解码的那条、以及载入途中用户改选的，按此刻的选择接回。
      unawaited(_restoreSecondarySubtitle(controller, session, restore: null));
    }
  }

  /// 恢复已记住的副字幕；这集从没选过副字幕、主字幕又是用户显式选定的（不会走
  /// [_handleEmbeddedSubtitleAutoLoad] 那条自动挑轨路径）时，按副字幕默认语言挑一条
  /// （反馈 Fz9HXThdSW）。
  Future<void> _restoreOrDefaultSecondarySubtitle(
    VideoPlayerController controller,
    VideoEpisodeSession session, {
    required VideoTrackRestore restore,
  }) async {
    await _restoreSecondarySubtitle(controller, session, restore: restore);
    if (!session.isCurrent) return;
    final String? primary = _currentSubtitleSource;
    final SubtitleTrackRef? primaryRef = SubtitleTrackRef.parse(primary);
    if (primary == null ||
        primaryRef == null ||
        primaryRef is SubtitleTrackOff) {
      return;
    }
    await _applyDefaultSecondarySubtitle(
      controller,
      session: session,
      restore: restore,
      primarySource: primary,
    );
  }

  /// 双语字幕的拆法偏好（字幕面板「双语字幕拆成主副」）。
  VideoBilingualSplitMode get _preferredBilingualSplit =>
      VideoBilingualSplitMode.fromName(_prefs.get(kVideoBilingualSplitPref));

  /// 副字幕默认语言（反馈 Fz9HXThdSW，参考 PotPlayer「次字幕语言」）：这集没记住过副字幕
  /// （null，不含「显式关闭」）且用户填了偏好时，从本地可选源里按偏好挑第一条命中、
  /// 能转文本、且不是主字幕那条（[primarySource]，null = 主字幕没挑到）的源挂成副字幕。
  /// 只是本次默认，**不持久化**——改了偏好下次打开就按新偏好挑；用户在菜单里显式选择才
  /// 记住。
  Future<void> _applyDefaultSecondarySubtitle(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoTrackRestore restore,
    required String? primarySource,
    List<SubtitleSource>? sources,
  }) async {
    if (!_driver.appliesDefaultSecondarySubtitle ||
        controller.isBlurayNavigationSession) {
      return;
    }
    if (_currentSecondarySubtitleSource != null) return;
    final List<String> preferences = parseSubtitleLanguagePreferences(
      appModel.prefsRepo.videoSecondarySubtitlePreferredLanguages,
    );
    if (preferences.isEmpty) return;
    final String? videoPath = _currentVideoPath;
    if (videoPath == null) return;
    final String bookUid = _activeBookUid;
    bool current() =>
        mounted &&
        session.isCurrent &&
        restore.isCurrent &&
        bookUid == _activeBookUid &&
        identical(_controller, controller) &&
        _currentSecondarySubtitleSource == null &&
        // 双语主字幕已经拆出另一行：它就是副字幕，不再另挑一条顶掉。
        !controller.secondaryIsSplitFromPrimary;
    final List<SubtitleSource> all =
        sources ??
        await listAllSubtitleSources(videoPath, langCode: _subtitleLanguageTag);
    if (!current()) return;
    final SubtitleSource? pick = pickSubtitleSourceByPreference(
      all,
      preferences,
      accept: (SubtitleSource s) =>
          s.toPersistedValue() != primarySource &&
          (!s.isEmbedded || isTextEmbeddedSubtitleSource(s)),
    );
    if (pick == null) return;
    final SubtitleCueLoadResult result = await loadSubtitleCueResult(
      pick,
      videoPath,
      bookUid,
      cancel: _embeddedSubtitleExtractCancelFor(videoPath),
    );
    if (!current() || result.isFailure || result.cues.isEmpty) return;
    controller.setSecondaryCues(result.cues);
    restore.land();
    _rebuild(() => _currentSecondarySubtitleSource = pick.toPersistedValue());
  }

  /// 观看统计的身份 `(uid, episodeIndex)` = 本页此刻播的那个视频：书架书（本地视频 /
  /// 流媒体书）是 `_activeBookUid`（本地每集独立页面，集下标恒 0）；远端与断点键
  /// [RemoteVideoPlaybackBackend.episodeIdentity] 同口径——合集连播 = (当前成员 id, 0)，换成员即换身份；
  /// host-playlist（同 id 多集）= (_activeBookUid, 集下标)，id 不变、按集覆盖并集分开。
  (String uid, int episodeIndex) get _watchStatsIdentity {
    final EpisodeProgressKey key = _contentEpisodeKey;
    return (key.uid, key.episodeIndex);
  }

  /// 这一集内容的身份键（卡片来源 / 观看统计）：远端按当前一程的身份（合集成员 id、host
  /// 集下标），书架书恒 `(本书, 0)`——统一合集 Phase 3 起每集是独立的库行。
  EpisodeProgressKey get _contentEpisodeKey => _backend.progressKeyOf(
    _episodeIdentity,
    bookKey: EpisodeProgressKey(_activeBookUid, 0),
  );

  /// 收掉当前观看采集器（页面销毁 / 换集换身份 / 回盘菜单，三处同一个收尾）：最后一段
  /// 观看、覆盖并集与看完上报**当场**发起，不推迟到退出 app（BUG-2251）。看完上报会经
  /// 远端客户端取追番身份（媒体服务器入库条目，[_remoteTrackingCompletion]）：登记进
  /// [_remoteTeardown]，本页自建的客户端等它用完再关（BUG-5012）；退出路径也经它等。
  void _closeWatchTracker() {
    final VideoWatchTracker? tracker = _watchTracker;
    _watchTracker = null;
    if (tracker != null) unawaited(_remoteTeardown.track(tracker.close));
  }

  /// 当前 [_watchTracker] 的覆盖并集偏好键；身份变了据此判「要不要重建」。
  String? _watchTrackerCoverageKey;

  /// 当前 [_watchTracker] 所看的原盘分集区间（[EpisodeAxisPlaybackSource]）；不是原盘
  /// 「全部播放」时为 null。
  BlurayMenuEpisode? _watchTrackerAxis;

  /// 计时开始方式已按偏好设定过（本页首次建 tracker 时一次）。
  bool _studyStartModeApplied = false;

  /// **学习统计身份**：观看时长、查词 / 制卡计数、收藏词的 per-video 归属、统计侧栏的
  /// 读数切片**同一个键** = [_watchStatsIdentity] 的 uid（时钟 `mediaKey`）。合集连播
  /// = 当前成员 id；媒体服务器 / 互联远端 = 远端条目 id；书架书 = [_activeBookUid]。
  ///
  /// 与它分开的是**回跳身份**（制卡历史 / 收藏句的 `bookKey` + 集下标锚点，
  /// [_activeBookUid] + [_favoriteSectionIndex]）：回跳要能重开本页、再按集下标落到那一集，
  /// 合集连播下它是起播的那条 id——两件事各一条身份，不共用一个值。
  ({String bookKey, String title}) get _studyStatsIdentity =>
      (bookKey: _watchStatsIdentity.$1, title: _title ?? '');

  /// Media server episodes (Jellyfin / Emby) report "watched to the end" to
  /// media tracking, which links them from the server's ids. Null for other
  /// remote sources (they have no ids to link from).
  Future<void> Function()? _remoteTrackingCompletion() {
    final RemoteVideoTrackingEpisodeFetch? client = _backend
        .capability<RemoteVideoTrackingEpisodeFetch>();
    final String? id = _driver.sourceItemId;
    if (!appModel.isMediaTrackingOn ||
        client == null ||
        id == null ||
        id.isEmpty) {
      return null;
    }
    return () async {
      final RemoteAnimeEpisode? episode = await client
          .remoteVideoTrackingEpisode(id);
      if (episode == null) return;
      await appModel.mediaTrackingService.recordRemoteVideoCompleted(
        episode,
        libraryBookUid: _bookRow?.bookUid,
      );
    };
  }

  /// Library video watched to the end: media tracking links it from the
  /// scraped metadata (or a mapping the user made).
  ///
  /// 身份在建采集器那一刻定死（BUG-5356）：原盘「全部播放」跨集时旧采集器离开时的
  /// 完成判定落在换身份之后，按当时的 [_activeBookUid] 报就把上一集的「看完」记到了
  /// 下一集头上。
  Future<void> Function() _libraryTrackingCompletionFor() {
    final String bookUid = _activeBookUid;
    final int episodeIndex = _currentEpisode;
    final bool seriesCompleted =
        _episodes.isNotEmpty && episodeIndex == _episodes.length - 1;
    return () async {
      if (!appModel.isMediaTrackingOn) return;
      await appModel.mediaTrackingService.recordVideoCompleted(
        bookUid: bookUid,
        collectionId: widget.playlistCollectionId,
        episodeIndex: episodeIndex,
        seriesCompleted: seriesCompleted,
      );
    };
  }

  /// Discord 动态的「在看这个视频」来源（`presence_hub.dart`）：跟观看统计同一个身份点
  /// （[_ensureWatchTracker]）走，播放 / 暂停 / 跳转由上报器盯控制器按锚点判。
  final PresencePlaybackReporter _presence = PresencePlaybackReporter();
  final DateTime _presenceStartedAt = DateTime.now();

  /// [_presence] 此刻报的视频（换片才重查封面）。
  String? _presenceUid;

  /// 把动态对齐到本页此刻播的视频。只报有本地 `video_books` 行的视频（隐私要能按
  /// bookUid 判）：互联远端 / 直接播放的媒体服务器集没有本地身份，不报；回看态与原盘
  /// 菜单里也不报。合集连播报合集名 + 集号（与选集轨道同一套解析），否则报视频标题。
  void _syncVideoPresence(VideoPlayerController controller, String title) {
    final VideoBookRow? row = _bookRow;
    final String uid = _watchStatsIdentity.$1;
    if (_sourceReviewActive ||
        _discLearningBlocked ||
        // 调用方随路由交进来的远端条目（互联对端 / 媒体服务器直接串流 / 在线源）：条目只
        // 在该来源内有 id，本机库里没有它（[VideoPlaybackBackend.favoriteOriginSourceId]
        // 同一判据）。
        _backend.favoriteOriginSourceId != null ||
        // 流式原盘的 [_bookRow] 是只作身份的伪行（[_initRemoteDisc]），库里没有它。
        widget.remoteDisc != null ||
        row == null ||
        row.bookUid != uid) {
      _presenceUid = null;
      _presence.clear();
      return;
    }
    final String? series = _playlistTitle?.trim();
    final bool inSeries =
        !_liveChannel &&
        series != null &&
        series.isNotEmpty &&
        _episodes.length > 1;
    int? episode;
    String? episodeTitle;
    if (inSeries &&
        _currentEpisode >= 0 &&
        _currentEpisode < _episodes.length &&
        _episodes[_currentEpisode].bookUid == uid) {
      final _PlaylistEpisodeRef ref = _episodes[_currentEpisode];
      episode = ref.episodeNumber;
      if (episode == null) {
        // 与选集轨道（[_episodePanelEntries]）同口径：整批解析文件名集号，原盘分集按顺序编号。
        final List<String> keys = <String>[
          for (final _PlaylistEpisodeRef e in _episodes)
            e.path.isNotEmpty ? e.path : e.title,
        ];
        episode =
            discEpisodeOrdinalsOf(keys)[_currentEpisode] ??
            parsedEpisodeNumbersOf(keys)[_currentEpisode];
      }
      episodeTitle = ref.displayTitle;
    }
    final BlurayMenuEpisode? axis = _discMenuActiveEpisode;
    final int axisStart = axis?.startMs ?? 0;
    final int? axisLength = axis == null || axis.endMs <= axis.startMs
        ? null
        : axis.endMs - axis.startMs;
    final Uri? knownCover = _presenceUid == uid
        ? _presence.base?.remoteCoverUrl
        : null;
    _presence.report(
      PresenceActivity(
        kind: PresenceKind.video,
        subject: PresenceVideoSubject(uid),
        title: inSeries ? series : (title.isEmpty ? row.title : title),
        progress: PresenceEpisodeProgress(
          episode: episode,
          episodeTitle: episodeTitle,
        ),
        remoteCoverUrl: knownCover,
        startedAt: _presenceStartedAt,
        studyMediaKind: kActivityMediaVideo,
        studyMediaKey: uid,
      ),
      source: controller,
      isPlaying: () => controller.isPlaying,
      position: () {
        final int? ms = controller.positionMs;
        return ms == null
            ? null
            : Duration(milliseconds: (ms - axisStart).clamp(0, 1 << 52));
      },
      duration: () {
        final int? ms = axisLength ?? controller.durationMs;
        return ms == null || ms <= 0 ? null : Duration(milliseconds: ms);
      },
      speed: () => controller.speed,
    );
    if (_presenceUid != uid) {
      _presenceUid = uid;
      unawaited(_resolveVideoPresenceLinks(uid));
    }
  }

  /// 刮削源的公开封面与条目页（判定在 [resolveVideoPresenceLinks]），查到后补进动态。
  Future<void> _resolveVideoPresenceLinks(String uid) async {
    try {
      final VideoPresenceLinks found = await resolveVideoPresenceLinks(
        appModel.database,
        bookUid: uid,
        collectionId: widget.playlistCollectionId,
      );
      if ((found.cover == null && found.page == null) ||
          !mounted ||
          _presenceUid != uid) {
        return;
      }
      _presence.updateBase(
        (PresenceActivity base) =>
            base.withScrapedLinks(cover: found.cover, page: found.page),
      );
    } on Object catch (e, st) {
      ErrorLogService.instance.log('VideoFushiPage.presenceLinks', e, st);
    }
  }

  /// Start fresh at the explicit continue action; review playback never feeds
  /// the watch coverage ledger, completion callbacks, or study clock.
  void _ensureWatchTracker(VideoPlayerController controller, String title) {
    if (_sourceReviewActive || _discLearningBlocked) return;
    if (_unattendedOpen.pending) return;
    // 动态与观看统计同一个身份点；回看与原盘菜单在上面就拒了（两者都不报动态：回看态
    // 只会从开页起、到「继续观看」止，进原盘菜单时 [_presence] 已随采集器一起清掉）。
    _syncVideoPresence(controller, title);
    // 每次 load 按当前身份建 / 复用观看统计采集器（换片复用同一 controller 实例）。
    // BUG-2587 之前门是「[_bookRow] 非空 = 书架书」：媒体服务器（Jellyfin / Emby）与
    // 互联远端播放没有 VideoBooks 行，观看时长 / 字幕字数一秒不进学习统计——本机播的
    // 就是本机的沉浸时间（与流媒体书「在 app 内看油管也是沉浸时间」同理），不该因为
    // 文件在服务器上就丢掉；host 端也从不替客户端记。远端按远端条目 id 键控：互联 =
    // host 的 bookUid（同步后与 host 同一媒体归并），媒体服务器 = 服务器条目 id；
    // 统计页对不在库的键已按「已删视频的历史」容错展示（段自带 title）。
    final (String uid, int episodeIndex) = _watchStatsIdentity;
    final String coverageKey = videoCoverageUid(uid, episodeIndex);
    // 原盘「全部播放」：采集器看的是当前这一集的时间轴（BUG-5356），区间变了同样重建。
    final BlurayMenuEpisode? axis = _discMenuActiveEpisode;
    final VideoWatchTracker? current = _watchTracker;
    if (current != null) {
      if (current.bookUid == uid &&
          _watchTrackerCoverageKey == coverageKey &&
          identical(_watchTrackerAxis, axis)) {
        return;
      }
      // 远端换成员 / host-playlist 换集：身份变了，封旧段、按新身份重建（覆盖并集在
      // attach 时按新键加载）。本地每集独立页面，走不到这里。
      _closeWatchTracker();
    }
    final FushiDatabase db = appModel.database;
    // 计时开始方式（与小说同一偏好）：首个 tracker 建好之前按偏好设定门的初始态，
    // 「首次开始播放后起表」要赶在 tracker 第一次报播放态之前。只在本页首次建表时读——
    // 换集 / 换成员不是「打开」。不在 initState 读：错误态 smoke 的 AppModel 未初始化。
    if (!_studyStartModeApplied) {
      _studyStartModeApplied = true;
      _studyClockGate.applyStartMode(
        appModel.prefsRepo.readerStudyClockStartMode,
      );
    }
    // 单集看完上报：媒体服务器的集（直接播放或已入库的 media-server:// 行）走
    // [_remoteTrackingCompletion]（按服务器 ProviderIds 关联）；其余书架书走本地链路；
    // 其余远端无可关联的身份，不报。
    final bool hasLibraryRow = _bookRow != null;
    _watchTrackerCoverageKey = coverageKey;
    _watchTrackerAxis = axis;
    final int axisLengthMs = axis == null ? 0 : axis.endMs - axis.startMs;
    _watchTracker =
        VideoWatchTracker(
            bookUid: uid,
            // v92：观看时长 + 字幕字数走唯一时钟 StudyClock。2026-11-07（取代 BUG-2108
            // 的首次覆盖口径）：时长 = 实际花在视频上的墙钟时间，暂停查词 / 回放 / 重看
            // 都计；不在看由 [_studyClockGate] 停表，挂机由空闲门截断（与阅读面同一
            // 设置）。按视频稳定身份键控（v39：同名不同视频统计不再互串）。本地视频
            // 每集独立页面（pushReplacement 换集）→ _activeBookUid 恒为当前集。
            clock: StudyClock(
              database: db,
              calendar: _activeStatCalendar,
              mediaKind: kActivityMediaVideo,
              mediaKey: uid,
              title: title,
              // 起表时再由计时门从设置刷（[applyStudyClockRun]）。
              idleTimeout: appModel.prefsRepo.readingIdleTimeout,
              // 与浏览器扩展视频同时播放时只一边入账时长（[VideoStudyAccrualArbiter]）。
              isActive: () => _studyAccrualClaim.timeAllowed,
              onWriteError: (Object e, StackTrace st) => ErrorLogService
                  .instance
                  .log('StudyClock.write(video)', e, st),
              handOffWrite: ExitFlushRegistry.instance.run,
            ),
            // 已看过的片内区间并集按视频身份持久化：只给字幕字数判「看过没」（次日
            // 重看不再计字；时长照计）。
            loadCoverage: () =>
                db.getMediaPlayCoverage(kMediaPlayCoverageVideo, coverageKey),
            saveCoverage: (String json) => db.setMediaPlayCoverage(
              kMediaPlayCoverageVideo,
              coverageKey,
              json,
            ),
            // BUG-3491（所有者 2026-10-17 拍板）：播放不再给库条目自动打「已看」勾；
            // 列表显示时间进度 + 百分比，续播 / 已看计数认「手动标记或进度到片尾区」。
            // 只保留单集看完的媒体追踪上报。
            // A media server episode reports from the server's ids even when it
            // was added to the library (`media-server://` rows): the library
            // row has no scraped ids of its own.
            // 直播频道的「时长」是滑动窗口长度，播到窗口末尾不是看完。
            onEpisodeCompleted: _liveChannel
                ? null
                : _remoteTrackingCompletion() ??
                      (hasLibraryRow ? _libraryTrackingCompletionFor() : null),
            onPlayingChanged: _studyClockGate.setPlaying,
          )
          // 后台放声音期间换集（远端连播）：新采集器同样只计时长不计字。
          ..countSubtitleChars = !_backgroundAudioActive
          // 原盘「全部播放」：位置 / 时长 / 当前句换到这一集自己的时间轴，完成判定按集长、
          // 覆盖并集与直接打开这一集同轴（BUG-5356）。
          ..attach(
            axis == null || axisLengthMs <= 0
                ? controller
                : EpisodeAxisPlaybackSource(
                    controller,
                    startMs: axis.startMs,
                    lengthMs: axisLengthMs,
                  ),
          )
          ..start();
    // tracker.start() 只起采样；起不起表由计时门定（建表时已在后台 / 被盖住就不起）。
    _studyClockGate.sync();
  }

  /// TODO-897 / BUG-805：本地视频资源缺失时弹中性对话框（资源位置变化 → 重新导入 /
  /// 删除条目 / 取消）。措辞中性、不诱导直删；删除走二次确认
  /// [_confirmMissingResourceDelete]。
  ///
  /// BUG-805 根因修复：旧「重新导入」是空操作（只 `nav.pop()` 退回视频库、不做任何
  /// 导入），用户点了看着「没反应」；真正能修复的「重新选择文件」重链动作却藏在
  /// 独立按钮里、且只对单视频显示。现在收敛成用户预期的两个真按钮——
  /// 「重新导入」= 真动作（[_reimportMissingResource]：单视频重链选文件、播放列表
  /// 打开导入对话框），「删除」= 删条目；不再有空操作 pop 与重复的「重新选择文件」。
  ///
  /// 误删缓解（Never-break-userspace 红线）：外接盘 / 网络盘未挂载时 `exists()` 也
  /// 返 false（误报缺失）。故①文案中性（「位置可能变化或磁盘未连接」），不预设是
  /// 「文件被删」；②「取消」是默认 / 主动作（停在缺失态，可重连磁盘后退页重进），
  /// 「删除」是次要、且本身再过一道 [video_delete_confirm] 二次确认；③播放列表
  /// （多集）单集缺失不提供删除（删除粒度只有整张 video book，删一整部太重），
  /// 只给「重新导入 / 取消」。
  Future<void> _promptMissingResource(String title) async {
    final VideoBookRow? row = _missingRow;
    // 仅单视频条目（非播放列表、非远端）提供「删除条目」；缺 row 也不提供删除。
    final bool canDelete =
        row != null && !_isPlaylist && _driver.offersLibraryRepair;
    final _MissingResourceChoice? choice =
        await showAppDialog<_MissingResourceChoice>(
          context: context,
          builder: (BuildContext ctx) => FushiAlertDialog(
            title: Text(t.video_resource_missing_title),
            content: Text(t.video_resource_missing_message(title: title)),
            actions: <Widget>[
              // 取消 = 默认 / 主动作：不删任何东西，停在缺失态。
              FushiTextButton(
                onPressed: () =>
                    Navigator.pop(ctx, _MissingResourceChoice.cancel),
                child: Text(t.dialog_cancel),
              ),
              // 重新导入 = 主修复动作（真动作，见 [_reimportMissingResource]）。
              FushiTextButton(
                onPressed: () =>
                    Navigator.pop(ctx, _MissingResourceChoice.reimport),
                child: Text(t.video_resource_missing_reimport),
              ),
              // 删除是次要动作（非默认、不染红强调），且后接二次确认。
              if (canDelete)
                FushiTextButton(
                  onPressed: () =>
                      Navigator.pop(ctx, _MissingResourceChoice.delete),
                  child: Text(t.dialog_delete),
                ),
            ],
          ),
        );
    if (!mounted) return;
    switch (choice) {
      case _MissingResourceChoice.reimport:
        await _reimportMissingResource(row);
      case _MissingResourceChoice.delete:
        await _confirmMissingResourceDelete(row!);
      case _MissingResourceChoice.cancel:
      case null:
        // 停在缺失态（不转圈）。可重连磁盘 / 移回文件后退页重进。
        break;
    }
  }

  /// BUG-805：缺失态「重新导入」的真实动作——替代旧的空操作 `nav.pop()`。
  ///
  /// - **单个本地视频**（非播放列表、非远端）：走重链 [_relinkMissingResource]——让
  ///   用户重新选真实文件、重写 `videoPath` 并原地重载，保留进度 / 字幕 / 音轨 / 倍速
  ///   等既有状态。这正是用户对「重新导入」的预期（重新指定这个视频的文件）。
  /// - **播放列表 / 其它**：打开与视频库共用的 [VideoImportDialog] 走真实导入流程，
  ///   导入成功后退回视频库（库内出现新条目）。至少是可见的真实动作，不再空转。
  Future<void> _reimportMissingResource(VideoBookRow? row) async {
    if (row != null && !_isPlaylist && _driver.offersLibraryRepair) {
      await _relinkMissingResource(row);
      return;
    }
    final NavigatorState nav = Navigator.of(context);
    final String? importedBookUid = await showAppDialog<String>(
      context: context,
      builder: (_) => VideoImportDialog(repo: widget.repo),
    );
    if (!mounted) return;
    // 导入成功（拿到新 bookUid）→ 退回视频库让用户从库里打开新条目；取消则停在缺失态。
    if (importedBookUid != null) nav.pop();
  }

  /// TODO-1133：缺失的本地视频「重新选择文件」——重链 [VideoBookRow.videoPath] 到
  /// 用户新选的真实文件并持久化，然后原地重新载入播放（保留进度 / 字幕 / 音轨 / 倍速
  /// 等所有既有状态，只换物理文件路径）。
  ///
  /// 泛化（好品味）：对**任意**缺失的本地视频都提供此动作，不对 app cache 目录加特例
  /// 分支——cache 被系统清空只是「文件失联」的一个子集。
  ///
  /// 拾取复用 [pickRealFilePathDetailed]（TODO-1112 已建的统一真实路径拾取：安卓有全
  /// 文件访问时走真实路径浏览器拿 content 之外的绝对路径、不复制到 cache；桌面 / iOS 及
  /// 安卓降级走 file_picker）。不新造第二套文件通道。出处为临时副本（iOS import 模式 /
  /// 安卓 cache）时先经 [adoptPickedVideoCopy] 挪进持久目录再落库——否则重链后的
  /// 路径过一阵又会失效（反馈 HfXM-ECaE8）。
  ///
  /// 只处理单视频（非播放列表、非远端）；调用点已用 canDelete 判据门控。
  Future<void> _relinkMissingResource(VideoBookRow row) async {
    final PickedFilePath? picked;
    try {
      picked = await pickRealFilePathDetailed(
        context: context,
        appModel: appModel,
      );
    } on PickedFileWithoutPathException {
      // 与改动前 pickRealFilePath 的契约一致：平台没给 path 时按未选处理。
      return;
    }
    if (picked == null || picked.path.isEmpty || !mounted) return;
    final String newPath = await adoptPickedVideoCopy(
      pickedPath: picked.path,
      isRealPath: picked.isRealPath,
      bookUid: row.bookUid,
    );
    if (!mounted) return;
    // 持久化新路径（BUG-5530）：按路径关联的列（videoPath、playlistJson 各集 path、
    // 规格 / ED2K 缓存、指着这个文件的刮削图）一次事务改过去；进度 / 字幕 / 音轨 /
    // 倍速等按 bookUid 的列不动。旧值不是本地绝对路径（早年入库的 content:// 等）时
    // 没有任何路径列可迁，只写 videoPath。
    final int migrated = await widget.repo.applyMediaFileMoves(
      moved: MovedMediaFiles(<String, String>{
        rootRegistry.localPathOrEmpty(row.videoPath): newPath,
      }),
    );
    if (migrated == 0) {
      await widget.repo.updateLocalMediaPaths(
        row.bookUid,
        videoPath: rootRegistry.toStored(newPath),
      );
    }
    // 重读最新行（承载新 videoPath + 其它未变列），清缺失态后原地重新载入播放。
    final VideoBookRow? updated = await widget.repo.getByBookUid(row.bookUid);
    if (updated == null || !mounted) return;
    setState(() {
      _bookRow = updated;
      _missingResource = false;
      _missingRow = null;
      _failed = false;
      _failureHealsOnOpen = false;
      _failReason = null;
      _failTorrentVideo = null;
    });
    _showOsd(t.video_resource_relink_success, severity: ToastSeverity.success);
    // 换了一份文件重新起播：新一程，沿 [_loadSingle] 传到 [_applyLoad]。缺失态下没有
    // 在播的位置可落。
    final VideoEpisodeSession session = _episodeSlot.open(
      _localEpisodeIdentity(_activeBookUid),
      exit: const VideoEpisodeExit.discard(),
    );
    await _loadSingle(updated, session);
  }

  /// 缺失态删除：二次确认后复用 repository 的完整删除 operation，DB 行、app-owned
  /// 资产回收与压缩处在同一维护门边界内；删完退回视频库。
  Future<void> _confirmMissingResourceDelete(VideoBookRow row) async {
    final NavigatorState nav = Navigator.of(context);
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => FushiAlertDialog(
        title: Text(t.video_delete_title),
        content: Text(t.video_delete_confirm(title: row.title)),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t.dialog_cancel),
          ),
          FushiTextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              t.dialog_delete,
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.repo.deleteVideoBookAndReclaimAssets(
      row.bookUid,
      dismissFromSources: true,
    );
    if (mounted) nav.pop();
  }

  /// 自动加载挑中的内封文本轨要整轨抽取：显示「正在读取完整字幕」+ 取消入口。
  /// 显示与撤下成对：这次读取一结束（[settled]，含被用户改选作废）就撤，只撤自己那一行。
  void _handleEmbeddedSubtitleAutoLoadPending(
    SubtitleSource source,
    Future<void> settled,
  ) {
    final String? videoPath = _currentVideoPath;
    if (!mounted || videoPath == null) return;
    final _EmbeddedTextFullLoad load = _EmbeddedTextFullLoad(
      label: source.label,
      videoPath: videoPath,
      selectSeq: null,
    );
    _rebuild(() => _primaryEmbeddedFullLoad = load);
    unawaited(
      settled.then((_) {
        if (mounted && identical(_primaryEmbeddedFullLoad, load)) {
          _rebuild(() => _primaryEmbeddedFullLoad = null);
        }
      }),
    );
  }

  /// 自动挑的那条轨已由播放器解码顶着显示
  /// （[VideoPlayerController.beginEmbeddedTextBridge]）：这才标成当前字幕源。提前标的话，
  /// 用户在等轨表时改选、那次又失败，菜单会高亮一条从没显示过的字幕。
  void _handleEmbeddedSubtitleAutoLoadLive(SubtitleSource source) {
    if (!mounted) return;
    _rebuild(() => _currentSubtitleSource = source.toPersistedValue());
  }

  void _handleEmbeddedSubtitleAutoLoad(
    DefaultEmbeddedSubtitleLoadResult result, {
    required VideoTrackRestores? restores,
  }) {
    if (!mounted) return;
    final SubtitleSource? loadedSource =
        result.status == DefaultEmbeddedSubtitleLoadStatus.loaded
        ? result.source
        : null;
    if (loadedSource != null) {
      setState(() => _currentSubtitleSource = loadedSource.toPersistedValue());
    }
    // 副字幕是另一项独立偏好：主字幕挑不到（条条都是别的语言）时照样按它挑。
    if (loadedSource != null || result.settledWithoutPrimary) {
      final VideoPlayerController? controller = _controller;
      if (controller != null && restores != null) {
        // 默认副字幕与这次自动挑轨同属一次载入，凭同一次的恢复票。
        unawaited(
          _applyDefaultSecondarySubtitle(
            controller,
            session: restores.secondary.session,
            restore: restores.secondary,
            primarySource: loadedSource?.toPersistedValue(),
          ),
        );
      }
    }
    if (!result.shouldNotifyFailure) return;
    final String label = result.source?.label ?? t.video_menu_subtitle_track;
    // 选中轨加载失败按真实原因给文案（BUG-4838：读盘卡住不再说成「图形或不支持的轨」）。
    final SubtitleCueLoadFailure? cueFailure = result.cueFailure;
    if (cueFailure == SubtitleCueLoadFailure.extractionCancelled) return;
    // 完整字幕没读出来，但播放器解码的字幕一直在显示：保留它（对用户最好——字幕没断、
    // 照样可查词制卡），只说明列表不会补全。不是「加载失败」。
    if (_controller?.isPlayerDecodedTextSubtitleActive ?? false) {
      _showOsd(
        t.video_subtitle_full_load_failed_live(label: label),
        severity: ToastSeverity.warning,
      );
      return;
    }
    final String? pending = result.source?.toPersistedValue();
    if (pending != null && _currentSubtitleSource == pending) {
      // 起播前按记住的选择标着它，但播放器也没能解码它：撤回标记，菜单不谎报。
      _rebuild(() => _currentSubtitleSource = null);
    }
    _showOsd(
      cueFailure == null
          ? t.video_subtitle_load_failed(label: label)
          : _subtitleFailureMessage(cueFailure, label),
      severity: ToastSeverity.error,
    );
  }

  /// 网页档进度写库：与本地书同一个写入口 [_recordProgress]（断点 + 片长），按远端流的门槛
  /// 记（[VideoProgressSource.remotePlayback]）：播放头近起点不算「看过」（站点自己从
  /// 片头起播 / 片头广告，不能把已有进度抹成 0）。
  Future<void> _recordWebProgress(String uid, int posMs) async {
    await _recordProgress(
      VideoProgressKey(uid),
      posMs,
      source: VideoProgressSource.remotePlayback,
    );
  }

  /// 本地片源的位置持久化（controller 每秒至多一次回调 / flush / dispose）。
  ///
  /// 统一合集 Phase 3 起每集是独立视频行 → 恒按 `(uid, 0)` 记。本机作为互联 host
  /// 时对端经 host 端点读的也是这一行（`video_progress`），本机自看的进度对端照样拿得到。
  Future<void> _recordLocalProgress(String uid, int posMs) async {
    // 原盘「全部播放」：位置在整条播放列表上，记到播放头所在的那一集、按那一集自己的
    // 时间轴与片长（播放器的时长是整条播放列表，BUG-5312 / BUG-5356）。
    final ({String uid, int positionMs, int durationMs})? episode =
        _discMenuEpisodeProgress(uid, posMs);
    await _recordProgress(
      VideoProgressKey(episode?.uid ?? uid),
      episode?.positionMs ?? posMs,
      source: VideoProgressSource.localPlayback,
      durationMs: episode?.durationMs,
    );
  }

  /// 本页一切播放断点写入的唯一出口（本地片源 / 网页档 / 远端流）：写进进度表
  /// （[VideoProgressStore.record]，门槛按 [source]），连同播放器此刻知道的真实片长
  /// （BUG-3491：合集续播靠它分清「已打勾的集重看到一半」与「看完了」，集卡靠它算观看
  /// 百分比）。[durationMs] 给了就用它（原盘「全部播放」里的一集）。源审阅期间不写。
  /// 返回这一拍盖的戳（没写为 null）。
  Future<int?> _recordProgress(
    VideoProgressKey key,
    int posMs, {
    required VideoProgressSource source,
    int? durationMs,
  }) {
    if (_sourceReviewActive) return Future<int?>.value();
    if (_unattendedOpenBlocks(posMs)) return Future<int?>.value();
    return VideoProgressStore.of(appModel.database).record(
      key,
      posMs,
      source: source,
      durationMs: durationMs ?? _controller?.durationMs,
    );
  }

  void _prewarmNextEpisodeSubtitleCache() {
    // 有自动连播目标集（顺序 = 下一集，随机 = 本轮挑中的那集）且其路径已知（本地）
    // 时后台预热其内嵌字幕缓存。远端集 path 为空（跳过）。
    final int? next = _autoAdvanceTargetEpisode();
    if (next == null) return;
    final String path = _episodes[next].path;
    // 只有本机文件有内嵌字幕可预热：流媒体书（直链 / 网页站地址）、网页档剧集都没有。
    if (!_driver.prewarmsEpisodeSubtitles ||
        path.isEmpty ||
        path == _lastPrewarmedEpisodePath ||
        isNetworkStreamUrl(path)) {
      return;
    }
    _lastPrewarmedEpisodePath = path;
    // 下一集的预热排在同一块盘上当前集的读盘之后（background）：两个整片顺序读同时压
    // 一块慢盘，当前集的字幕更晚出来、播放也跟着卡。换集时还没开始的预热随取消信号撤掉。
    unawaited(
      prewarmEmbeddedSubtitleCache(
        path,
        cancel: _embeddedSubtitleExtractCancelFor(path),
        background: true,
      ),
    );
  }

  String _safeFileName(String input) =>
      input.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  /// 用户这一集已有别的字幕选择时，起播后把后端默认字幕下好、登记成菜单里的
  /// 「服务端字幕」行（[RemoteBackendDefaultSubtitlePlan.listOnly]），不挂到播放上。
  ///
  /// 反馈 1QkmT2vVTm：此前这种情况根本不下载，`_episode.remoteSubtitlePath` 留空，host 上的
  /// 日语字幕从菜单消失、选不回来。失败只留痕（菜单如实没有这一行），换集作废；
  /// 期间断流恢复不作废（恢复不会重新登记）。
  Future<void> _listRemoteBackendDefaultSubtitle(
    VideoSubtitleSourceProvider sources, {
    required String? fileName,
    required VideoEpisodeSession seq,
  }) async {
    try {
      final File subtitle = await sources.downloadDefaultSubtitle(
        seq.identity,
        fileName: fileName,
        sidecars: seq.state.remoteSidecarSubtitles,
      );
      final List<AudioCue> cues = await _loadExternalSubtitleCues(
        subtitle.path,
        sources.itemOf(seq.identity).id,
      );
      if (!seq.isEpisodeCurrent || !mounted) return;
      if (cues.isEmpty) {
        debugPrint(
          '[VideoFushiPage] remote default subtitle not listed: '
          'no cues parsed from ${p.basename(subtitle.path)}',
        );
        return;
      }
      _rebuild(() => seq.state.remoteSubtitlePath = subtitle.path);
    } on Exception catch (e) {
      debugPrint('[VideoFushiPage] remote default subtitle listing failed: $e');
    }
  }

  /// 翻转锁定 / 沉浸模式（TODO-101；锁屏按钮 / Shift+L 快捷键 / 常驻解锁按钮共用）。
  ///
  /// 进入：抑制 media_kit 控制条对鼠标 hover / 点击的响应（[_buildVideoControlsInner]
  /// 里 gate `AdaptiveVideoControls` 的指针），顶/底栏按钮不再弹；查词与快捷键不受影响。
  /// 退出：恢复控制条响应，并 [_pokeControlsVisible] 立刻把控制条唤回一次（给用户「已解锁」
  /// 的即时反馈，且 poke 在解锁后才放行）。可见性走 [_immersiveLocked]（[ValueNotifier]，
  /// 全屏路由也生效）。
  void _toggleImmersiveLock() {
    final bool next = !_immersiveLocked.value;
    _clearRailHover();
    _immersiveLocked.value = next;
    if (_portraitBars) {
      setState(() => _systemBarsVisible = !next);
      unawaited(_applyVideoImmersiveMode());
    }
    // 翻转后把视频左侧锁 / 解锁按钮唤回一次（TODO-126）：进入沉浸即露出解锁口、退出沉浸
    // 即露出锁按钮，给用户即时反馈；随后照常 2s 淡出。
    _pokeLockButton();
    if (next) {
      _showOsd(t.video_immersive_locked, icon: Icons.lock_outline);
      // 锁定后 media_kit 控制条不再弹（指针被 IgnorePointer 挡），镜像同步收起、字幕
      // 落回用户位置基线（无控制条可遮挡，不需避让；TODO-129）。
      // _markControlsVisible(false) 在锁态分支里会同时 _setCursorHidden(true)（TODO-318）。
      _markControlsVisible(false);
    } else {
      _showOsd(t.video_immersive_unlocked, icon: Icons.lock_open_outlined);
      // 解锁瞬间把控制条唤回（poke 在 _immersiveLocked 复位后才放行），让用户立刻
      // 看到顶/底栏回来、确认已退出沉浸模式。光标也同步唤回（即时反馈，TODO-318）。
      _setCursorHidden(false);
      _pokeControlsVisible();
    }
  }

  VideoImmersiveMode get _videoImmersiveMode =>
      appModel.prefsRepo.videoImmersiveMode;

  // 「指针控制」门控（控制条按钮 / 滚轮 / 右键菜单等触摸/鼠标发起的完整控制）：
  // 沉浸锁定态仅 full 模式放行，防止误触。
  bool get _immersiveAllowsFullControls =>
      !_immersiveLocked.value || _videoImmersiveMode == VideoImmersiveMode.full;

  // 「快捷键」门控（键盘 / 手柄 / 裸空格发起的播放动作）：full 或 shortcutAndLookup
  // （快捷键+查词）放行。与 [_immersiveAllowsFullControls] 分离，使 shortcutAndLookup
  // 能在挡住触摸误触的同时放行显式快捷键输入。
  bool get _immersiveAllowsShortcuts =>
      !_immersiveLocked.value ||
      _videoImmersiveMode == VideoImmersiveMode.full ||
      _videoImmersiveMode == VideoImmersiveMode.shortcutAndLookup;

  // 触摸双击左右区 seek：沉浸锁定态仅 full 模式放行。shortcutAndLookup 不放行触摸
  // 跳转（跳转改由快捷键完成），故这里不含 shortcutAndLookup。
  bool get _immersiveAllowsDoubleTapSeek =>
      !_immersiveLocked.value || _videoImmersiveMode == VideoImmersiveMode.full;

  bool get _immersiveAllowsLookup =>
      !_immersiveLocked.value ||
      _videoImmersiveMode == VideoImmersiveMode.full ||
      _videoImmersiveMode == VideoImmersiveMode.shortcutAndLookup ||
      _videoImmersiveMode == VideoImmersiveMode.lookupOnly;

  // 键盘 / 手柄 / 裸空格快捷键统一门控：仅在 [_immersiveAllowsShortcuts] 时执行。
  void _runWhenImmersiveAllowsShortcuts(VoidCallback action) {
    if (!_immersiveAllowsShortcuts) return;
    action();
  }

  /// 把本页路由登记成「播放页」：底下的浏览页据此让网页别跟着播（BUG-4084）。
  final PlaybackRouteMark _playbackRouteMark = PlaybackRouteMark();

  @override
  void dispose() {
    // 先停帧探针：它会把残留的最后一窗打掉。退页前那一秒往往正是要看的那一窗（卡死
    // / 黑闪就发生在退出之前），丢掉它等于丢掉现场。必须排在任何拆页步骤之前。
    _frameProbeRelease.release();
    // 没有哪一程起播还是当前的：在途任务的 `isCurrent` 从此恒 false。
    _episodeSlot.close();
    _danmakuControllerField?.dispose();
    _danmakuControllerField = null;
    _playlistStillExists.dispose();
    // 播放列表是进程内共享的（换页后的新页接着用），只摘本页的监听。
    _youtubePlaylist?.removeListener(_onYoutubePlaylistChanged);
    // 拍板台 42UUu_kcwD-media：离页即让出系统媒体会话（已被别的页面 / 有声书 /
    // 音乐接手时只拆自己的监听）。
    _backgroundMediaSession?.dispose();
    _backgroundMediaSession = null;
    // 反馈 kEFPY4cuKZ：离开这部作品 = 撤掉它的作品级配置覆盖层。
    _playbackPrefsRelease.release();
    WorkProfileScope.instance.leave(this);
    _playbackRouteMark.dispose();
    _subtitleMaskDraft.dispose();
    _themeSongTracker.dispose();
    _themeSongChapters.dispose();
    _unregisterVideoRemote();
    // 退页时高级制卡对话框可能还开着：它的缓冲副本 / 缩略图缓存跟着页面走。
    _discardAdvancedMiningSession();
    _episodeSlot.cancelTask(VideoEpisodeTaskKind.discBinding);
    // 退页即停整轨转文字：强杀在途的抽轨 ffmpeg（否则它会在后台把整个文件读完）。
    _cancelGraphicSubtitleOcr();
    // 内封文本字幕的整轨抽取同理（BUG-4838）。
    _cancelEmbeddedSubtitleExtracts();
    _graphicSubtitleOcrJob.dispose();
    _controller?.removeListener(_onDiscNavigationChanged);
    _controller?.removeListener(_onRemoteDiscBufferingChanged);
    _discardRemoteTimingAudio();
    videoDiag(VideoDiagCategory.video, VideoDiagLevel.info, 'page close');
    _disposedDuringSourceReview = _sourceReviewActive;
    _externalNavigationRelease.release();
    _playbackRemoteRelease.release();
    _controllerLookupRelease.release();
    _companionHook.dispose();
    unawaited(_favoriteChangesSub?.cancel());
    _favoriteChangesSub = null;
    // BUG-2043：加载中就被退出（ESC / 系统返回）而还没压上全屏路由 → 接管来的原生
    // 全屏由本页亲自退，不能把窗口留在「原生全屏、栈上无全屏路由」的悬空态。
    _handedOverFullscreenRelease.release();
    _detachControllerChapterListener();
    // 网页档：退窗口全屏、拆会话、归还底层合成（[_WebVideoPlaybackController.dispose]）；
    // 会话还没接上就退页的那只在 [_pendingDriver] 上。
    _pendingDriver?.dispose();
    _pendingDriver = null;
    _driver.dispose();
    _contentFullscreenRelease.release();
    // BUG-2105：进程级显示态（系统栏回调 / 横屏锁 / macOS 交通灯）统一在
    // [_releaseVideoDisplayClaim] 里按所有者记账还原——本页不是最后一个持有者
    // （换集期间新页已认领）就不得还原，否则会把新页刚设好的显示态掰掉。
    _displayClaimRelease.release();
    // 小窗必须在退页时还原：页面没了、窗口却还是个无边框置顶小窗，用户就只剩
    // 任务管理器可用了（见 mini_window.part.dart 的 [_disposeMiniWindow]）。
    // 画中画订阅的取消与小窗还原一起登记在 initState（类体内，`cancel_subscriptions`
    // lint 看得见），这里在原位置撤。
    _miniWindowRelease.release();
    // 离开播放页 = 看完了：把「看完再制卡」列表写进 Anki（异步，不挡退出）。必须在
    // controller / notifier 释放前取好 `ref` 与在途任务。
    _flushStagedMinesOnExit();
    _exitFlushRelease.release();
    // 悬停离开的意图确认表活得比本页久就会在已 dispose 的 State 上关栈（_popNestedPopupAt
    // → setState），故与其它 debounce 一起在这里收掉。
    _cancelHoverLeaveResume();
    _volumePersistDebounce?.cancel();
    unawaited(ExitFlushRegistry.instance.track(_flushPersistedVideoVolume()));
    unawaited(ExitFlushRegistry.instance.track(_audioChoiceCommit.flush()));
    _speedPersistDebounce?.cancel();
    unawaited(ExitFlushRegistry.instance.track(_flushPersistedVideoSpeed()));
    // 先把根 Overlay 浮层 entry 摘除/释放，再 clear 浮层栈：entry 一旦移除就不会再被
    // 根 Overlay 重建 _buildPopupOverlay，杜绝销毁期用失效 State 重建浮层（退视频红屏）。
    final OverlayEntry? entry = _popupOverlayEntry;
    if (entry != null) {
      removeAndDisposeOwnedOverlayEntry(entry);
      _popupOverlayEntry = null;
    }
    _popup.clear();
    _volumeDisplay.dispose();
    _closeWatchTracker();
    _studyClockGate.dispose();
    _studyAccrualClaim.release();
    _stopAdaptiveQuality();
    // TODO-1276：撤销首帧就绪监听 + 兜底定时器（回调读 _controller，须在 dispose 前摘）。
    _networkOpenDiagnoseTimer?.cancel();
    _networkOpenDiagnoseTimer = null;
    _firstFramePromoteTimer?.cancel();
    _firstFramePromoteTimer = null;
    _controller?.removeListener(_promoteVideoReadyOnFirstFrame);
    _controller?.removeListener(_syncWindowAspectRatioLock);
    _controller?.dolbyVisionColorsUnsupportedNotifier.removeListener(
      _onDolbyVisionColorsUnsupportedChanged,
    );
    _controller?.removeListener(_syncRemotePlaybackPausedState);
    _detachControllerChapterListener();
    _controller?.setOnCompleted(null);
    _controller?.onUserPlaybackStart = null;
    unawaited(_clearWindowAspectRatioLock());
    // TODO-057: 退出播放器还原屏幕亮度——把进页快照写回（iOS 系统级亮度），未
    // 取过快照时 Android 侧设回「跟随系统」(-1)。防止把用户系统亮度永久留在拖动后值。
    unawaited(_brightness.restore(previous: _enterBrightness));
    // TODO-099 / BUG-973 / BUG-2105：方向允许态与 macOS 交通灯的还原已并入
    // [_releaseVideoDisplayClaim]（dispose 开头调用，按所有者记账），此处不再各自还原。
    _clearClipExportState();
    // TODO-669：销毁缩略图预览（作废在途取帧 + 销毁离屏 Player + 释放末帧）。
    _disposeThumbnailPreview();
    // BUG-772：首开在途 controller（尚未赋给 _controller）主动 dispose，触发 loadToken++
    // 让在途 load() 的 _isCurrentLoad 判据翻假、干净放弃后续原生下发，杜绝在已离开页面
    // 上把 libmpv/WGC 完整拉起再拆的 GPU churn。identical 守卫避免与 _controller 二次
    // dispose 同一实例（首开成功后 _pendingController 已置 null，二者不会同时非空同指）。
    if (_pendingController != null &&
        !identical(_pendingController, _controller)) {
      _pendingController!.dispose();
    }
    _pendingController = null;
    _controller?.dispose();
    // BUG-5012：本页自建的流客户端排在 controller 之后关——controller 释放时的最后一次
    // 断点写入、退出路径发起的落库与停止上报都已登记进 [_remoteTeardown]，等它们用完。
    _backend.release(_remoteTeardown);
    _videoFocusNode.dispose();
    _titleNotifier.dispose();
    _videoTimeShowsRemainingNotifier?.dispose();
    _doubleTapRipple.dispose();
    // TODO-364：先摘控制条可见性派生监听，再 dispose 各 notifier（监听回调读多个 notifier，
    // 顺序错会在 dispose 后回调里触碰已释放对象）。
    _mediaKitControlsVisible.removeListener(
      _applyControlsVisibilityFromMediaKit,
    );
    _immersiveLocked.removeListener(_applyControlsVisibilityFromMediaKit);
    _videoSidePanel.removeListener(_applyControlsVisibilityFromMediaKit);
    _videoControlPopover.removeListener(_applyControlsVisibilityFromMediaKit);
    _subtitleListVisible.removeListener(_applyControlsVisibilityFromMediaKit);
    _subtitleListVisible.removeListener(_logSubtitleListToggleForDiag);
    _episodeListVisible.removeListener(_applyControlsVisibilityFromMediaKit);
    _episodeListVisible.removeListener(_syncControlsHold);
    _liveChatVisible.removeListener(_applyControlsVisibilityFromMediaKit);
    _videoControlEditMode.removeListener(_applyControlsVisibilityFromMediaKit);
    _videoSidePanel.removeListener(_syncStudyClockLocalCover);
    _videoControlEditMode.removeListener(_syncStudyClockLocalCover);
    // BUG-1798：与上面六个门控同批摘监听（顺序同理——回调读多个 notifier，先摘再 dispose）。
    _lookupOverlayActive.removeListener(_applyControlsVisibilityFromMediaKit);
    _lookupOverlayActive.dispose();
    _subtitleListVisible.dispose();
    _subtitleSearchRequests.dispose();
    _subtitleBrowser.dispose();
    _subtitleBrowserMine.dispose();
    _episodeListVisible.dispose();
    _liveChatVisible.dispose();
    _advancedMiningPanelOpen.dispose();
    _episodeSlot.cancelTask(VideoEpisodeTaskKind.liveChatProbe);
    _liveChat?.dispose();
    _liveChat = null;
    _videoSidePanel.dispose();
    _controlPopoverHoverDismiss.dispose();
    _videoControlPopover.dispose();
    _videoControlEditMode.dispose();
    _controlLayoutNotifier.dispose();
    _immersiveControlLayoutJson.dispose();
    _customActionBindingsNotifier.dispose();
    _subtitleMenu.dispose();
    _immersiveLocked.dispose();
    _lockButtonHideTimer?.cancel();
    _lockButtonVisible.dispose();
    _discMenuChromeHideTimer?.cancel();
    _discMenuChromeVisible.dispose();
    _discExitHold.dispose();
    _lockButtonHovered.dispose();
    _osdTimer?.cancel();
    _osdNotifier.dispose();
    _mineNotices.dispose();
    _manualFrameOcrRequests.dispose();
    _minesInFlight.dispose();
    _stagedMineCount.dispose();
    _portraitTab.dispose();
    _longPressSpeedBadge.dispose();
    _seekHoldTimer?.cancel();
    _subtitleStyleNotifier.dispose();
    _autoAdvanceCountdownTimer?.cancel();
    _autoAdvanceCountdownNotifier.dispose();
    _remoteSwitchPhase.dispose();
    _levelHudTimer?.cancel();
    _levelHudNotifier.dispose();
    _blackFlickerNoticeNotifier.dispose();
    _remoteDiscBufferingNoticeNotifier.dispose();
    _mediaKitControlsVisible.dispose();
    _restartHideTimerSignal.dispose();
    _videoSurfaceTapSignal.dispose();
    _controlsHeld.dispose();
    _videoControlsVisible.dispose();
    _videoJumpAutoHideOrNull?.dispose();
    _videoJumpPrefsOrNull?.dispose();
    _videoJumpHistoryRevision.dispose();
    _railHovered.dispose();
    _cursorHidden.dispose();
    super.dispose();
  }

  /// 退出视频 / 退全屏的销毁期保护（BUG-121）。根 Overlay 的查词浮层 entry 跨路由生存，
  /// 比本 State 活得久；路由 pop 当帧本 State 先 `deactivate`，随后**同帧 layout 阶段**
  /// 根 Overlay 的 [LayoutBuilder] 仍会重建 entry → 内层经 `appModel`(ref.read) / `mixinTheme`
  /// (Theme.of) 做祖先查找，而 deactivated element 上的查找不安全 → 抛异常红屏。
  /// `OverlayEntry.remove()` 在 build/layout 阶段会延迟到 post-frame，摘除来不及拦本帧；
  /// 故置位此标志，让浮层 builder 在销毁期一律空渲染（[_buildPopupOverlay]）。
  bool _overlayInert = false;

  @override
  void deactivate() {
    _overlayInert = true;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    // GlobalKey 重挂等重新激活场景：恢复正常渲染，下次 build 的 _syncPopupOverlay 重建浮层。
    _overlayInert = false;
  }

  /// 本页键盘焦点的单一所有者：所有「把焦点还给 media_kit [Video]」的回收都走
  /// 它，判据集中在 [_canOwnVideoFocus]。
  ///
  /// 取代原先散在 29 处的 `_refocusVideo()` / `_reclaimVideoFocusIfOwned()` 手写
  /// 补丁——那些补丁每个都自带一套略有出入的门控，漏一处就是一类「快捷键失灵」
  /// 用户报告（如字幕波形对轴弹窗关闭后没有归还）。覆盖层一律用
  /// [PageFocusOwnership.guardOverlay] 包裹，异常/取消路径也不会把键盘搁浅。
  late final PageFocusOwnership _focusOwnership = PageFocusOwnership(
    node: _videoFocusNode,
    canOwn: _canOwnVideoFocus,
  );

  /// 「视频此刻应当持有键盘」的统一判据。
  ///
  /// 前提：[_videoFocusNode] 必须仍在焦点树上。全屏期间窗口侧 controls 经
  /// [VideoControlsFocusGate] 卸载，保证退全屏后节点被窗口侧重新 attach——否则
  /// 节点是孤儿时任何请求都只会静默挂起（这正是 TODO-040 修掉的根因）。
  bool _canOwnVideoFocus(FocusReclaimCause cause) {
    if (!mounted) return false;
    // 播放器未就绪时 [Video] 尚未挂载、节点未 attach，请求焦点无意义。
    if (_controller == null) return false;
    // 查词浮层活动期间不抢焦点（用户在查词，不应让空格控制视频）。浮层栈**全空**
    // 是由关栈汇聚点 [_popNestedPopupAt] 以 [FocusReclaimCause.popupDismissed]
    // 通知的，那一刻栈已空，故该 cause 不受本门控约束。
    if (cause != FocusReclaimCause.popupDismissed && _hasVisiblePopup) {
      return false;
    }
    // 手柄重设计 P3：可导航浮层面板（剧集轨 / 侧栏）打开期间焦点归 PanelFocusScope
    // 所有，页面不抢。少了这一条就是纯回归：面板开着时画面仍可点，用户点一下画面
    // （reclaim(gesture)）或查完词关浮层（reclaim(popupDismissed)）焦点就被拽回页面
    // 节点，而 PanelFocusScope 只在 visible 边沿认领一次、不复领 ⇒ 面板仍开着，
    // _handleVideoGamepadButton 继续让 dpad/A 给焦点兜底，于是 dpad 既进不了面板、
    // 也不再调音量/seek —— 比 P3 之前更差（之前至少还能调音量）。面板关闭时通知先
    // 翻假，归还路径不受影响。字幕列表不在集内（BUG-2040）：它不领焦点，列表开着时
    // 页面照常收回焦点。
    if (_videoNavigablePanelOpen) return false;
    // 生命周期回前台是全局回调，本页上方可能压着设置对话框 / 菜单 / 导入遮罩
    // （键盘所有者路由：窗口模式=本页路由，全屏期间=全屏路由）。此时抢焦点会
    // 夺走对话框的键盘（Never break userspace）——那些覆盖层各自的 guardOverlay
    // 返回点会归还。
    if (cause == FocusReclaimCause.appResumed) {
      final ModalRoute<Object?>? owner = _videoFullscreenActive
          ? _videoFullscreenRoute
          : ModalRoute.of(context);
      if (owner != null && !owner.isCurrent) return false;
    }
    return true;
  }

  /// media_kit 控制条自动隐藏时长，与两端控制主题的 `controlsHoverDuration` 同源（2s）。
  static const Duration _videoControlsHoverDuration = Duration(seconds: 2);

  /// 控制条 / 侧边锁按钮 / 浮动 rail 的显隐淡入淡出时长（TODO-435），单一真相源。
  /// 与 media_kit 的 `controlsTransitionDuration` 默认对齐：桌面 150ms、移动 300ms。
  /// [_desktopControlsTheme] / [_mobileControlsTheme] / [_buildLockToggleButton] /
  /// [_buildVideoSideActionRail] 都读它，将来调一处全部跟随，不再各写各的 200ms。
  /// 墨水屏 / 系统「减弱动态效果」下经 [fushiMotionDuration] 归零，控制条与全部
  /// 跟随者一次改单点全部生效（UI 巡检 PR-4）。
  Duration get _videoControlsTransitionDuration => fushiMotionDuration(
    context,
    _isDesktopVideoControls
        ? _kDesktopVideoControlsFade
        : _kMobileVideoControlsFade,
  );

  /// 当前是否有承载光标操作的 overlay 打开（设置 / 音轨等浮层 [_videoSidePanel]，或
  /// 字幕跳转列表 [_subtitleListVisible]，TODO-329）。有 overlay 时光标不该被沉浸 /
  /// 自动隐藏定时吃掉（用户要在 overlay 上操作）；纯沉浸锁（无 overlay）静止超时仍隐藏
  /// 画面光标（BUG-258）。
  ///
  /// BUG-1798：**查词浮层栈**（根 Overlay 的 [_popupOverlayEntry]）此前漏在集外。它是本页
  /// 最需要光标的覆盖层——用户要在弹窗里点词、点发音、拖 resize 把手、滚正文——但查词期间
  /// 控制条照常 2s 自动淡出，`visible=false && !_hasVideoOverlay` 于是把 [_cursorHidden]
  /// 置真，[_buildCursorOverlay] 铺一层 `cursor: none` 盖满视频区。查词浮层子树除右下角
  /// resize 把手外不声明任何 cursor（`dictionary_popup_layer.dart` 唯一一处 MouseRegion），
  /// cursor 解析下穿到该层 → **鼠标悬在弹窗上时 OS 光标直接消失**。media_kit fork 侧的
  /// `hideMouseOnControlsRemoval`（`controls_theme.part.dart`）同样只排除了字幕列表 / 选集
  /// 列表，对查词弹窗也是漏项，两层 `none` 叠加。搜索中（[DictionaryPopupController.isSearchingUi]）
  /// 与已出结果同等对待：dismiss barrier 在搜索期就已挂上（见 [shouldShowLookupDismissBarrier]），
  /// 那一刻起指针语义就归浮层，光标不能消失。
  bool get _hasVideoOverlay =>
      _videoSidePanel.value != null ||
      _videoControlPopover.value != null ||
      _subtitleListVisible.value ||
      _liveChatVisible.value ||
      _episodeListVisible.value ||
      _videoControlEditMode.value ||
      _lookupOverlayActive.value;

  /// 「查词浮层此刻占着指针」的门控真值（BUG-1798）。
  ///
  /// 与 [_hasVideoOverlay] 其余五项一样是 [ValueNotifier]——[_applyControlsVisibilityFromMediaKit]
  /// 的输入必须全是可订阅的 notifier，否则值变了没有任何东西触发重跑派生（光标策略会停在
  /// 上一次的结论上）。真值由 [_syncPopupOverlay] 单向推入（那里是浮层栈变化的唯一收口），
  /// getter 一律读这里，不再各处直接读 [_popup]，避免两个真相源漂移。
  ///
  /// 判据与 [shouldShowLookupDismissBarrier] 同源：**有可见浮层或正在搜索**即为真。barrier
  /// 在搜索期就已挂上并接管全屏命中，那一刻起光标就该归浮层管。
  final ValueNotifier<bool> _lookupOverlayActive = ValueNotifier<bool>(false);

  /// 手柄重设计 P3：可用 D-pad 逐行浏览的两类面板任一打开（剧集轨 / 侧栏）。与
  /// [_hasVideoOverlay] 刻意不同集：控件 popover 与控制条编辑模式不是「行浏览」
  /// 表面，D-pad 在那里仍按 video scope 解析。
  ///
  /// 字幕列表（[_subtitleListVisible]）**刻意不在集内**（BUG-2040）：它不领焦点
  /// （subtitle.part.dart 里没包 PanelFocusScope），列表开着时焦点仍在画面上，裸方向键
  /// / D-pad 照常是 seek / 音量而不是在列表里选行。本 getter 是键盘 resolver 让位
  /// （[resolveVideoKeyboardShortcut]）、手柄让位（[_handleVideoGamepadButton]）与
  /// 页面拒抢焦（[_canOwnVideoFocus]）三条门的共同真相源，这里少一项三条门一起放开；
  /// 若把字幕列表加回来而不同时包 PanelFocusScope，就是「dpad 既进不了列表也不调音量」。
  ///
  /// 全屏字幕浏览器盖住整个画面、自己领焦点，在集内。
  bool get _videoNavigablePanelOpen =>
      _episodeListVisible.value ||
      _videoSidePanel.value != null ||
      _subtitleBrowser.isShown;

  // BUG-371：字幕跳转列表是 **push-aside** 侧栏（[_videoWithSubtitlePanel] 的
  // `Row[Expanded(video), 面板列]`，TODO-314），把画面挤窄到左侧、**不遮挡**叠在画面上
  // 的左 / 右浮动操作 rail。故强压制门控**不含**字幕列表显隐——开字幕列表时左 / 右控制
  // 按钮应继续可见可用（用户：「字幕列表只是侧边栏，左边的按钮应该还可以换出」）。仅真正盖在
  // 控制条之上的 overlay（[_videoSidePanel] 设置 / 音轨 / 倍速等）和编辑态才压制。
  bool get _videoSideActionRailStronglySuppressed =>
      _videoSidePanel.value != null || _videoControlEditMode.value;

  /// 是否当前用 media_kit 桌面控制条（仅桌面三端有 hover 自动隐藏语义）。
  bool get _isDesktopVideoControls {
    switch (Theme.of(context).platform) {
      case TargetPlatform.windows:
      case TargetPlatform.macOS:
      case TargetPlatform.linux:
        return true;
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return false;
    }
  }

  /// seek bar hover 回调（TODO-669）：fork 桌面 seek bar 把 hover 比例（轨道内宽
  /// 权威值，null = onExit）回调到这里。仅桌面 theme 接此回调（移动端触屏无 hover）。
  ///
  /// 转发到取帧调度器：[fraction]==null → 隐藏浮层（作废在途取帧）；否则即时更新
  /// 浮层位置 + 时间戳，桌面本地文件（[_thumbnailPreview] 已建）取帧、远端流 /
  /// 取帧器缺失则 timestampOnly。调度器为 null（理论上桌面恒有，防御）时静默忽略。
  void _onSeekBarHover(double? fraction) {
    final VideoThumbnailPreviewController? preview = _thumbnailPreview;
    if (preview == null) return;
    // 远端流无离屏取帧器 → desktop:false 让调度器走 timestampOnly（只显时间戳）。
    final bool canGrab = _thumbnailGrabber != null;
    preview.request(fraction, desktop: canGrab);
  }

  /// 在 [load] 成功后建立 / 重置缩略图预览（TODO-669）。仅桌面构造调度器；本地
  /// 文件视频额外构造离屏取帧器（实时取帧），远端流不构造取帧器（走 timestampOnly）。
  /// 视频路径变（换集）时销毁旧取帧器 + 调度器、按新路径重建。
  void _setupThumbnailPreview(String? videoPath) {
    if (!_isDesktopVideoControls) {
      // 移动端：完全不创建（零新增运行时、零行为变化）。
      _disposeThumbnailPreview();
      return;
    }
    // 路径未变且已建好 → 复用（避免每次 load 丢掉已经攒起来的帧缓存）。
    final bool pathChanged = _thumbnailGrabber?.videoPath != videoPath;
    if (_thumbnailPreview != null && !pathChanged) return;

    _disposeThumbnailPreview();

    // 远端流（http/s）或无本地路径 → 不建取帧器（调度器仍建，走 timestampOnly）。
    // 纯音频没有画面：每次 hover 起一个 ffmpeg 取帧注定失败，同样只显时间戳。
    final bool isLocalFile =
        videoPath != null &&
        _driver.grabsThumbnailsFromFile &&
        !isAudioOnlyMediaPath(videoPath) &&
        Uri.tryParse(videoPath)?.scheme != 'http' &&
        Uri.tryParse(videoPath)?.scheme != 'https';
    final OffscreenVideoFrameGrabber? grabber = isLocalFile
        ? OffscreenVideoFrameGrabber(videoPath: videoPath)
        : null;
    _thumbnailGrabber = grabber;
    _thumbnailPreview = VideoThumbnailPreviewController(
      grabber: grabber != null
          ? grabber.grab
          // 无取帧器（远端流）：取帧函数恒返回 null，调度器据此 timestampOnly。
          : (int _) async => null,
      durationMsProvider: () => _controller?.durationMs ?? 0,
      // 已取过的位置同步命中，零延迟出图、不闪 spinner（回扫 / 抖动的常态路径）。
      cachedFrameLookup: grabber?.cachedFrame,
      // 首次 hover 就探明取帧可不可用并暖一格缓存，别让这段算进第一张图的等待。
      onWarmUp: grabber == null ? null : () => unawaited(grabber.warmUp()),
    );
  }

  void _disposeThumbnailPreview() {
    _thumbnailPreview?.dispose();
    _thumbnailPreview = null;
    _thumbnailGrabber?.dispose();
    _thumbnailGrabber = null;
  }

  /// 弹窗词头行 / 「⋯」里由视频页执行的动作，都作用于**当前查词那句**（[_lastLookupCue]）：
  /// 重播本句 / 跳到此句 / 收藏。前两个与字幕跳转列表行尾的 ▶ 同源
  /// （[VideoPlayerController.skipToCue]），用户在浮层里不必先关浮层再去字幕列表找回那一行。
  /// 「复制原句」是弹窗自己的按钮，取句见 [copySentenceHandlerForLayer]。
  ///
  /// 仅顶层（[index] == 0，真查词那句）有；嵌套递归查词层不属于某条字幕句。没有锚定 cue
  /// （无字幕轨 / gap 中查词）时重播与跳转无处可去，置灰而不是隐藏——位置恒定。
  @override
  List<DictionaryPopupHostAction> Function()? popupHostActionsFor(int index) =>
      index == 0 ? _videoPopupHostActions : null;

  List<DictionaryPopupHostAction> _videoPopupHostActions() {
    final bool hasCue = _lastLookupCue != null && _controller != null;
    final bool favorited = _currentVideoSentenceIsFavorited;
    return <DictionaryPopupHostAction>[
      DictionaryPopupHostAction(
        slot: PopupHeaderButton.replaySentence,
        glyph: DictionaryPopupHostGlyph.replay,
        label: t.popup_header_button_replay,
        enabled: hasCue,
        onTap: _replayLookupCue,
      ),
      DictionaryPopupHostAction(
        slot: PopupHeaderButton.playFromSentence,
        glyph: DictionaryPopupHostGlyph.playFrom,
        // 复用字幕跳转列表行尾 ▶ 的文案：同一动作不造第二套说法。
        label: t.video_subtitle_list_jump,
        enabled: hasCue,
        onTap: _jumpToLookupCue,
      ),
      DictionaryPopupHostAction(
        slot: PopupHeaderButton.favoriteSentence,
        glyph: favorited
            ? DictionaryPopupHostGlyph.sentenceFavorited
            : DictionaryPopupHostGlyph.sentenceFavorite,
        label: t.popup_header_button_favorite_sentence,
        active: favorited,
        onTap: _toggleFavoriteSentenceForVideo,
      ),
    ];
  }

  /// 「复制原句」/ 菜单里的原句：顶层取整句字幕（[_lookupSentenceText]），嵌套层照基类。
  @override
  Future<String> Function()? copySentenceHandlerForLayer(
    int index,
    DictionaryPopupController controller,
  ) => index == 0
      ? PopupSentenceBridge.copyHandlerOf(_lookupSentenceText)
      : super.copySentenceHandlerForLayer(index, controller);

  /// 关闭查词浮层栈中第 [index] 层及其之上（点遮罩 / 返回 / 浮层滑动·Esc 都汇聚到此）。
  ///
  /// 关栈后若整栈已空且本次是因查词暂停了播放，则恢复播放——这是恢复播放的唯一汇聚点，
  /// 覆盖所有关闭路径（BUG-072）。
  /// True while any popup layer is actually visible (the persistent warm slot,
  /// BUG-094, sits hidden in the stack between lookups so it never counts).
  bool get _hasVisiblePopup => _popup.hasVisiblePopup;

  /// Index of the top-most visible popup layer, or -1 when only the hidden warm
  /// slot remains.
  int get _topVisiblePopupIndex => _popup.lastVisibleIndex;

  /// TODO-1052：查词浮层 barrier 上「水平拖过阈关一层」。判轴/累积/阈值全部收在
  /// [LookupDismissBarrier] 内（BUG-1757：横拖不再进手势竞技场，判轴改为可单测的
  /// 显式规则）。过阈关一层 =
  /// [_popNestedPopupAt]（[_topVisiblePopupIndex]），与光标 B/Esc / 返回键逐层退回
  /// 同语义，不清整栈（清整栈仍是点真空白的 tap）。
  void _dismissTopNestedPopup() {
    _popNestedPopupAt(_topVisiblePopupIndex);
  }

  /// Shift-悬停在 barrier 上「连续切换查词」的节流锚 + 去重键（TODO-756a，与阅读器
  /// [ReaderFushiPage.onDismissBarrierHover] 同语义）。[Offset.zero] / 空句 / -1 表示
  /// 未进入（松开 Shift / 离开时复位），下次按 Shift 进入即触发。
  Offset _barrierHoverLastPos = Offset.zero;
  String _barrierHoverLastSentence = '';
  int _barrierHoverLastGrapheme = -1;

  /// 画面字幕悬停最后一次发起查词的查词起点（[subtitleLookupSpan] 的 start），与
  /// [_barrierHoverLastSentence] 一起构成「同一个词」的去重键；复位时机同上两个键。
  int _barrierHoverLastSpanStart = -1;

  /// 桌面 Shift-鼠标悬停在查词浮层 dismiss barrier 上「连续切换查词」（BUG-861，与阅读器
  /// [ReaderFushiPage.onDismissBarrierHover] 同语义）。
  ///
  /// 根因：首次查词打开浮层后，全屏 dismiss barrier（[_buildPopupOverlay]）盖在字幕之上，
  /// 字幕盒自己的 [MouseRegion.onHover]（[VideoSubtitleOverlay] 的 `_handleShiftHover`）被
  /// barrier 遮住收不到 hover——barrier 是此时**唯一**还能接 hover 的入口。阅读器早已在
  /// barrier 外层挂 `Listener(onPointerHover: onDismissBarrierHover)` 转发换词，视频页此前
  /// 只有 `GestureDetector`（无 hover 转发），故「按住 Shift 连续切换查词」在首弹后失效。
  ///
  /// 门控与字幕盒 `_handleShiftHover` 一致（TODO-756a/b）：按住 Shift 或开了「悬停即查词」
  /// 才换词；8px 平方阈值节流（与 `_kShiftHoverThresholdPx` 同构）避免每像素抖动都查；
  /// 命中同一字符（同句同 grapheme）短路去重，避免同词反复 `replaceStack` 闪烁 / 刷 FFI。
  /// 换词经 [_handleSubtitleLookupTap] → [_lookupAt]（`replaceStack: true` 复用热槽无缝替换）。
  void _onDismissBarrierHover(PointerHoverEvent event) {
    // 到这里的 hover 一定是用户的鼠标：BUG-1798 时代 [_pokeControlsVisible] 会派合成
    // hover，浮层开着时它落不到 media_kit 的 MouseRegion、改落进本回调污染指针记账与换词
    // 去重键，故曾按设备号过滤；BUG-2453 起控制条唤醒改走显式信号（fork `wakeSignal`），
    // 页面不再合成任何指针事件，过滤随之删除。
    // BUG-880：浮层打开时 barrier 盖住一切、页面根 Listener 收不到 hover，故在此持续更新
    // 最后指针位置，让「静止光标 + 按 Shift」在浮层已开时也能立即换词（在 Shift 门控之前，
    // 未按 Shift 也照常记录）。
    _lastGlobalPointerPos = event.position;
    // 悬停离开判定必须排在下面的 Shift 门控**之前**：Shift-悬停开的会话，用户松开 Shift
    // 再把鼠标移开是最自然的「我看完了」动作，而那之后的 hover 事件全会被下面的早退吞掉。
    _evaluateHoverLeave(event.position);
    if (!HardwareKeyboard.instance.isShiftPressed &&
        !ReaderFushiSource.instance.hoverAutoLookup) {
      // 未按 Shift 且未开「悬停即查词」：复位节流锚 + 去重键，使下次按 Shift 进入即触发。
      _barrierHoverLastPos = Offset.zero;
      _barrierHoverLastSentence = '';
      _barrierHoverLastGrapheme = -1;
      _barrierHoverLastSpanStart = -1;
      return;
    }
    final double dx = event.position.dx - _barrierHoverLastPos.dx;
    final double dy = event.position.dy - _barrierHoverLastPos.dy;
    if (_barrierHoverLastPos != Offset.zero &&
        dx * dx + dy * dy <
            VideoFushiPage.barrierHoverThresholdPx *
                VideoFushiPage.barrierHoverThresholdPx) {
      return;
    }
    _barrierHoverLastPos = event.position;
    // 命中反查复用与 barrier 点击换词（[_onDismissBarrierTap]）同一命中句柄，全局坐标契约
    // 一致（[PointerHoverEvent.position] 已是全局坐标）。
    final SubtitleCharHit? hit = _pictureSubtitleHitAt(event.position);
    // 非嵌套（仅顶层可见）且命中画面字幕字符才换词——与点 barrier 换词的
    // [shouldSwitchWordOnBarrierTap] 同门控（嵌套态换词会误把整栈 replaceStack 替换掉）。
    if (hit != null &&
        VideoFushiPage.shouldSwitchWordOnBarrierTap(
          topVisibleIndex: _topVisiblePopupIndex,
          hitSubtitle: true,
        )) {
      _handleSubtitleHoverLookup(
        hit.sentence,
        hit.graphemeIndex,
        hit.charRect,
        hit.cue,
      );
      return;
    }
    // BUG-879/881：画面字幕没命中，再反查**字幕列表侧栏**——barrier 全屏盖在推挤式侧栏上，
    // 抢走 hover，故 Shift 悬停列表里下一个词若不在此反查就连续换不了词（与 barrier tap 的
    // 列表兜底 [_onDismissBarrierTap] 对称）。复用 barrier hover 的「同句同 grapheme」去重键
    // （cue.text 作句 key）避免同词反复 replaceStack 闪烁。
    // 聊天回放栏与字幕列表同为推挤式侧栏，同一条反查（[_sideListHitAt]）。
    final _SideListHit? listHit = _sideListHitAt(event.position);
    if (listHit != null) {
      if (listHit.text == _barrierHoverLastSentence &&
          listHit.graphemeIndex == _barrierHoverLastGrapheme) {
        return;
      }
      _barrierHoverLastSentence = listHit.text;
      _barrierHoverLastGrapheme = listHit.graphemeIndex;
      // 列表这条仍按「同句同 grapheme」去重；画面字幕的「同词」键随之作废，免得回到画面
      // 同一句时拿列表查词之前的起点误判成同一个词。
      _barrierHoverLastSpanStart = -1;
      listHit.lookup(fromHover: true);
    }
  }

  /// 悬停查词的统一去重入口（BUG-861）：字幕盒自己的 [MouseRegion]（`onCharHover` →
  /// `_handleShiftHover`）与浮层 barrier（[_onDismissBarrierHover]）两条 hover 路径都汇聚
  /// 到这里。首弹后 barrier 盖不住的字符可能被两条路径同时命中，用「同句同 grapheme」短路
  /// 去重，保证一次移动只换一次词（否则同词双 `replaceStack` 会闪烁 / 重复刷 FFI）。点击查词
  /// （`onCharTap` → [_handleSubtitleLookupTap]）不经此入口，故重复点同字仍照常重查。
  ///
  /// 查词卡顿：去重键从「同句同 grapheme」放宽为「同一个词」——划过一个三字词原先要连查
  /// 三次（每个字各一次 replaceStack + FFI）。判据见 [isSameSubtitleHoverWord]：命中字位落
  /// 在当前查词高亮（引擎回报的命中词）里，或与上次悬停的查词起点（[subtitleLookupSpan]，
  /// 拉丁词回退到词首）相同，都视为同一个词。
  void _handleSubtitleHoverLookup(
    String sentence,
    int graphemeIndex,
    Rect charRect,
    AudioCue? cue,
  ) {
    final int spanStart = subtitleLookupSpan(sentence, graphemeIndex).start;
    if (isSameSubtitleHoverWord(
      sentence: sentence,
      graphemeIndex: graphemeIndex,
      spanStart: spanStart,
      cueStartMs: (cue ?? _lastLookupCue)?.startMs,
      lastSentence: _barrierHoverLastSentence,
      lastSpanStart: _barrierHoverLastSpanStart,
      activeHighlight: _activeSubtitleLookupHighlight,
    )) {
      return;
    }
    _barrierHoverLastSentence = sentence;
    _barrierHoverLastGrapheme = graphemeIndex;
    _barrierHoverLastSpanStart = spanStart;
    unawaited(
      _handleSubtitleLookupTap(
        sentence,
        graphemeIndex,
        charRect,
        cue,
        fromHover: true,
      ),
    );
  }

  /// 悬停查词会话里，指针「离开字幕与浮层」的判定（barrier 的 hover 是浮层打开后唯一
  /// 还能感知指针的入口）。命中字幕 / 字幕列表 = 还在查词区里挪（下游会换词），撤表；
  /// 两处都没命中 = 指针在空白上，起一张意图确认表（[VideoFushiPage.hoverLeaveResumeGrace]），
  /// 到期后由 [_fireHoverLeaveResume] 复核全部条件再关栈续播。
  ///
  /// 表只起一次、不随移动续期：续期会让「一路划过空白」永远等不到到期。指针落到浮层上
  /// 由浮层自己的 [MouseRegion] 撤表（[_setPointerOverLookupPopup]）。
  void _evaluateHoverLeave(Offset globalPos) {
    if (!_lookupOpenedByHover) return;
    if (!_hasVisiblePopup) return;
    if (_pointerOverLookupPopup || _videoCaretActive) {
      _cancelHoverLeaveResume();
      return;
    }
    if (!ReaderFushiSource.instance.resumeOnLookupLeave) return;
    final double dx = globalPos.dx - _hoverLeaveLastPos.dx;
    final double dy = globalPos.dy - _hoverLeaveLastPos.dy;
    if (_hoverLeaveLastPos != Offset.zero &&
        dx * dx + dy * dy <
            VideoFushiPage.hoverLeaveThresholdPx *
                VideoFushiPage.hoverLeaveThresholdPx) {
      return;
    }
    _hoverLeaveLastPos = globalPos;
    // 命中用**宽**容差（不传 exactOnly）：与悬停换词同一口径。字幕行周围半字宽的裙边仍
    // 算「在字幕上」，避免指针在字与字之间的缝里划过时反复起表 / 撤表。
    if (_pictureSubtitleHitAt(globalPos) != null ||
        _sideListHitAt(globalPos) != null) {
      _cancelHoverLeaveResume();
      return;
    }
    _armHoverLeaveResume();
  }

  /// 浮层自己的 [MouseRegion] 回报指针进 / 出（[_buildNestedPopupLayer]）。进浮层立即
  /// 撤表（用户要读词条）；出浮层直接起表——出浮层之后指针可能停在空白上一动不动，
  /// 那种情况下 barrier 一个 hover 事件都不会再来，只靠 [_evaluateHoverLeave] 会永远
  /// 等不到判定。
  void _setPointerOverLookupPopup(bool over) {
    if (_pointerOverLookupPopup == over) return;
    _pointerOverLookupPopup = over;
    if (over) {
      _cancelHoverLeaveResume();
      return;
    }
    _armHoverLeaveResume();
  }

  void _cancelHoverLeaveResume() {
    _hoverLeaveResumeTimer?.cancel();
    _hoverLeaveResumeTimer = null;
  }

  /// 指针进 / 出应用内悬浮球（反馈 5yWS2o6U6q）。进球撤表：移到球上是要操作应用，
  /// 不是离开去看视频。出球重新起表：球外可能是空白（随后 barrier 的 hover 会接着
  /// 判），也可能直接出了窗口（之后不会再有任何 hover 事件，不起表视频就卡在暂停）；
  /// 到期由 [_fireHoverLeaveResume] 复核全部门控（回到字幕 / 浮层上、宿主路由被
  /// 反馈页盖住都会挡下）。
  void _onFloatingBallPointerChanged() {
    if (!mounted) return;
    if (appFloatingBallPointerInside.value) {
      _cancelHoverLeaveResume();
    } else {
      _armHoverLeaveResume();
    }
  }

  /// 指针离开了「字幕 + 浮层」这整片查词面（全屏 barrier 的 [MouseRegion] exit = 指针
  /// 离开窗口，或浮层的 exit = 指针移出浮层）。起表而不直接关：指针可能只是从浮层挪回
  /// 字幕上继续查下一个词，到期复核会把那种情况挡掉。
  void _armHoverLeaveResume() {
    if (!_lookupOpenedByHover || !_hasVisiblePopup) return;
    if (!ReaderFushiSource.instance.resumeOnLookupLeave) return;
    if (_videoCaretActive) return;
    _hoverLeaveResumeTimer ??= Timer(
      VideoFushiPage.hoverLeaveResumeGrace,
      _fireHoverLeaveResume,
    );
  }

  /// 全屏 barrier 的 [MouseRegion] exit。两种来路，处理相同：
  ///
  /// ① 指针离开了**整个窗口**——此后 barrier 一个 hover 事件都不会再来，必须自己起表，
  ///    否则视频卡在暂停等不到人。这是本回调存在的理由。
  /// ② 指针移到**浮层上**——BUG-2633 给浮层补了 [lookupOverlayHitClaim] 之后，浮层会
  ///    认领命中、barrier 不再被 hitTest，于是也会收到 exit（补壳之前不会，旧注释按
  ///    那个前提写的，现已失效）。这一路**无害且不可观测**：MouseTracker 在同一次
  ///    同步派发里先发 exit 再发 enter，紧随其后的浮层探针 enter 会
  ///    `_setPointerOverLookupPopup(true)` → `_cancelHoverLeaveResume()` 把表撤掉，
  ///    [VideoFushiPage.hoverLeaveResumeGrace] 的计时器活不过这一次派发。
  ///
  /// 这条不变式依赖两件事：MouseTracker 的「exit 先于 enter」派发顺序，以及 arm /
  /// cancel 都是同步的。**别把它们改成异步**，否则指针从画面移进浮层会误触发续播。
  void _handlePointerLeftLookupSurface() {
    _pointerOverLookupPopup = false;
    _hoverLeaveLastPos = Offset.zero;
    _armHoverLeaveResume();
  }

  /// 意图确认表到期：把全部门控重新核一遍（表起表之后状态可能已变——指针回到字幕上、
  /// 进了浮层、用户自己关了浮层、光标会话接管），成立才走关栈汇聚点
  /// [_popNestedPopupAt]（恢复播放 / 清草稿 / 收回焦点全在那儿，与点空白关闭**同一条**
  /// 路径，不另起一套恢复逻辑）。
  void _fireHoverLeaveResume() {
    _hoverLeaveResumeTimer = null;
    if (!mounted) return;
    if (!VideoFushiPage.shouldAutoResumeOnHoverLeave(
      enabled: ReaderFushiSource.instance.resumeOnLookupLeave,
      openedByHover: _lookupOpenedByHover,
      hasVisiblePopup: _hasVisiblePopup,
      pointerOverPopup: _pointerOverLookupPopup,
      // 到期这一刻按最后已知指针位置复核：起表后指针可能已挪回字幕上，而中途的
      // hover 事件若都落在节流阈值内不会撤表。
      overSubtitle:
          _pictureSubtitleHitAt(_lastGlobalPointerPos) != null ||
          _sideListHitAt(_lastGlobalPointerPos) != null,
      caretHoldsPause: _videoCaretActive,
      hiddenByDialog: lookupPopupHiddenByDialog,
      pointerOverFloatingBall: appFloatingBallPointerInside.value,
    )) {
      return;
    }
    _popNestedPopupAt(0);
  }

  /// BUG-094: seed one persistent, hidden warm popup slot on open so its
  /// [DictionaryPopupWebView] cold-loads popup.html/JS/CSS ONCE while idle and
  /// is reused warm for every lookup — no per-lookup cold-load (white flash) in
  /// the video player. Low-memory mode keeps no warm slot (disposes on close).
  void _seedWarmPopup() {
    if (!mounted) return;
    // 成功路径调用，此刻 AppModel 必已初始化 → 安全读取真实 lowMemory 设入 controller
    // （seedWarmSlot/dismissAt 据此决定是否保留热槽）。
    _popup.lowMemory = appModel.prefsRepo.lowMemoryMode;
    setState(() => _popup.seedWarmSlot());
    _syncPopupOverlay();
    // 诊断时间轴（2026-09-22）：这一行是「小内存模式为什么查词变慢」的分叉点——低内存
    // 下 seedWarmSlot 早退、热槽不存在，之后每次查词都要冷建 WebView。把分叉的**事实**
    // 记下来，排查时不必再去猜用户开没开那个开关。
    videoDiag(
      VideoDiagCategory.warmSlot,
      VideoDiagLevel.info,
      'seed host=video low-memory=${_popup.lowMemory} '
      'seeded=${_popup.entries.isNotEmpty}',
    );
  }

  /// 查词浮层打开时，点根 Overlay 全屏 dismiss barrier 的处理：**非嵌套**（只有顶层可见）
  /// 时若点到同句另一个字幕字符则**切换查词**（对该字符走 [_lookupAt]：已暂停故不重复暂停、
  /// 页内查词的持有不放手，`replaceStack` 替换可见浮层）→ 保持暂停、弹窗切到新词；否则
  /// （命中空白/控件区，或处于嵌套态）[_popNestedPopupAt] 逐层关，栈全关时放手并
  /// 恢复播放。门控判据见 [VideoFushiPage.shouldSwitchWordOnBarrierTap]。
  ///
  /// 根因 1（BUG-???，用户报）：barrier 全屏盖在字幕之上、抢走点击 → 单层查词点同句第二个
  /// 词只会关栈+恢复播放。barrier 先反查字幕字符命中即可「点词换词、保持暂停」。
  /// 根因 2（TODO-758 / BUG-410）：嵌套查词时底部字幕仍清晰渲染、字符矩形持续绑定，点第
  /// 2+ 个窗外面常落在字幕文字上 → 无条件反查会 `replaceStack` 把整栈替换掉（顶层窗没关而是
  /// 被换成新词）。故反查仅在 [_topVisiblePopupIndex] <= 0（非嵌套）时生效。
  ///
  /// 触摸长按 / 双击触发的换词走 [_barrierTouchLookupAt]，命中与嵌套门控同一口径。
  void _onDismissBarrierTap(Offset globalPos) {
    // TODO-758 / BUG-410: 「点字幕换词」仅在非嵌套（只有顶层可见 / 仅剩隐藏热槽）时保留——
    // 单层查词点同句另一个字符切换查词是合理交互。嵌套态（存在父层）下底部字幕仍清晰渲染、
    // 其字符矩形持续绑定，点第 2+ 个窗外面常落在字幕文字上；若仍走反查会 replaceStack 把整栈
    // 替换掉（顶层窗没关而是被换成新词）。故仅当 [shouldSwitchWordOnBarrierTap] 为真才反查。
    //
    // BUG-910：反查用 `exactOnly: true`（只在点**落在字形矩形内**才算命中）。查词的胖手指裙边
    // 容差（TODO-971 半字宽 ≈18px + BUG-825 描边级垂直边）本服务「点小字好点中」，但 barrier
    // 判「关闭 vs 切词」若也吃这套 halo，字幕行周围约 18px 空白会被误判成「命中字幕」→ 把「点
    // 空白想关闭继续看」当成「切词重查」，暂停冻结字幕下反复重查同一句（用户报「点空白一直
    // 重复查一个词」）。exactOnly 让空白 halo 落回 dismiss+续播（恢复 BUG-410 备注承诺的「落
    // 纯空白正常」），点在字上仍切词。悬停换词 / Shift 查词是查词意图，仍用宽容差（不改）。
    final SubtitleCharHit? hit = _pictureSubtitleHitAt(
      globalPos,
      exactOnly: true,
    );
    // 触摸设成长按 / 双击触发时，单击字幕与单击空白同义（关浮层）；换词用所选手势，
    // 见 [_barrierTouchLookupAt]。
    if (_subtitleTouchLookup.tapLooksUp(_barrierPointerKind) &&
        VideoFushiPage.shouldSwitchWordOnBarrierTap(
          topVisibleIndex: _topVisiblePopupIndex,
          hitSubtitle: hit != null,
        )) {
      unawaited(
        _handleSubtitleLookupTap(
          hit!.sentence,
          hit.graphemeIndex,
          hit.charRect,
          hit.cue,
        ),
      );
      return;
    }
    // BUG-874：底部字幕没命中，再反查**字幕列表侧栏**——barrier 全屏盖在推挤式侧栏之上、
    // 抢走点击，故点列表里下一个词若不在此反查就只会关掉浮层。命中某行某字符即切换查词
    // （[_handleSubtitleListLookup] → [_lookupAt] 的 `replaceStack`，保持浮层与暂停）。这是
    // 列表行文本明确点在某字符上的显式换词意图，不吃底部字幕那条的嵌套门控
    // （[shouldSwitchWordOnBarrierTap]）——replaceStack 本就重置整栈，等价于一次新查词。
    //
    // BUG-910：反查同样用 `exactOnly: true`——列表面板占右半屏、行文本满宽，若吃半字格裙边
    // 容差，点面板行距 / 行尾空白想关闭浮层会被误判成「切列表里的词」反复重查（用户报「点半
    // 个屏幕外的空白一直重复查一个词」；截图里查到的词根本不在画面字幕里、只在列表面板里）。
    // exactOnly 只在点**落在列表字形盒内**才切词，点面板空白落回下方 dismiss+续播。
    // 聊天回放栏同理（[_sideListHitAt]：字幕列表 / 聊天栏同一口径）。
    final _SideListHit? listHit = _sideListHitAt(globalPos, exactOnly: true);
    if (listHit != null) {
      listHit.lookup();
      return;
    }
    // TODO-834（反转 TODO-720 / BUG-403）：点**所有弹窗外**的真空白 = 一次性清整栈
    // （[_popNestedPopupAt(0)] → controller.dismissAt(0) 保留隐藏热槽 BUG-092，并在关栈
    // 汇聚点触发会话收尾：恢复播放 / 清草稿 / 收回焦点）。落在字幕文字上的反查门控
    // [shouldSwitchWordOnBarrierTap]（TODO-758 / BUG-410）保持不变，已在上方先判。
    _popNestedPopupAt(0);
  }

  /// 浮层打开时，触摸长按 / 双击字幕上的另一个字 = 换词（与 [_onDismissBarrierTap] 的
  /// 单击换词同一条命中口径与嵌套门控）。不可换词时返回 null，手势退回普通的点击关窗。
  VoidCallback? _barrierTouchLookupAt(Offset globalPos) {
    final SubtitleCharHit? hit = _pictureSubtitleHitAt(
      globalPos,
      exactOnly: true,
    );
    if (hit == null ||
        !VideoFushiPage.shouldSwitchWordOnBarrierTap(
          topVisibleIndex: _topVisiblePopupIndex,
          hitSubtitle: true,
        )) {
      return null;
    }
    return () => unawaited(
      _handleSubtitleLookupTap(
        hit.sentence,
        hit.graphemeIndex,
        hit.charRect,
        hit.cue,
      ),
    );
  }

  /// BUG-1592：[cue] 是被点字符**所属的那条 cue**，直接当查词/制卡锚点透传
  /// （`overrideCue`）。此前不传，锚点靠 [resolveVideoLookupAnchorCue] 去主字幕流按播放
  /// 位置猜——主字幕关掉只开副字幕时主流为空，锚点恒 null，制卡区间塌成 `0..0`（句子音频
  /// 空 + 封面抽第 0 秒的片头黑帧）；主副同开时点副字幕还会错锚到主字幕那句。
  ///
  /// [fromHover]：本次查词是不是悬停发起的（[_handleSubtitleHoverLookup] 传 true）。它
  /// 决定「指针离开后自动关栈续播」对本次会话是否生效；默认 false 使所有点击入口
  /// （`onCharTap` / barrier 点字换词）保持既有行为——鼠标移开不关浮层。
  ///
  /// [maxGraphemes]：手柄查词模式的选区右端上限，原样交给 [_lookupAt]（null = 不截）。
  /// 返回 [_lookupAt] 的命中高亮长度（字素数；沉浸门控挡下 / 查不到 = 0）——点击入口
  /// 不关心它，手柄查词模式据此算选区右端（[measureMatch] = true，副屏接手时也量）。
  Future<int> _handleSubtitleLookupTap(
    String sentence,
    int graphemeIndex,
    Rect charRect,
    AudioCue? cue, {
    bool fromHover = false,
    int? maxGraphemes,
    bool measureMatch = false,
  }) {
    if (!_immersiveAllowsLookup) return Future<int>.value(0);
    _lookupOpenedByHover = fromHover;
    if (!fromHover) _cancelHoverLeaveResume();
    return _lookupAt(
      sentence,
      graphemeIndex,
      charRect,
      overrideCue: cue,
      maxGraphemes: maxGraphemes,
      measureMatch: measureMatch,
    );
  }

  /// BUG-3319：暂停 OCR 层点字查词。图形字幕没有 Dart 侧 cue，以前这里传 null 锚点 →
  /// 制卡区间 `0..0`（无句子音频、无同步片段、封面抽片头黑帧）。先从 mpv
  /// `sub-start` / `sub-end` 取在屏那句的真实时间窗建锚点（文本 = 被点的 OCR 句），
  /// 再走与文本字幕完全相同的 [_handleSubtitleLookupTap] → `_lastLookupCue` → 制卡区间。
  /// 画面上没有字幕（mpv 无 `sub-start`）时锚点为 null：视频若根本没有字幕时间
  /// （galgame 实况、硬字幕），按「无字幕时间时的句子音频」设置猜一段区间当锚点
  /// （拍板台 lmJyeqpCaO，默认不截 → 仍走当前帧静图）。
  Future<void> _handleGraphicSubtitleOcrLookupTap(
    VideoPlayerController controller,
    String sentence,
    int graphemeIndex,
    Rect globalRect,
  ) async {
    if (!_immersiveAllowsLookup) return;
    final AudioCue? anchor = await controller.currentGraphicSubtitleCue(
      text: sentence,
    );
    // 读 mpv 属性期间页面关闭 / 换集（controller 被替换）：不再查词。
    if (!mounted || !identical(_controller, controller)) return;
    final AudioCue? effectiveAnchor =
        anchor ?? _beginUntimedSentenceAudio(controller, sentence);
    unawaited(
      _handleSubtitleLookupTap(
        sentence,
        graphemeIndex,
        globalRect,
        effectiveAnchor,
      ),
    );
  }

  /// 图形字幕 OCR 查词层。引擎解析与漫画在线直读同一口径（引擎偏好 / Lens 上传
  /// 同意 / 低置信度交 AI 重读），见 `graphic_subtitle_ocr.dart`。
  Widget _buildGraphicSubtitleOcrOverlay(VideoPlayerController controller) {
    return ValueListenableBuilder<int>(
      valueListenable: _manualFrameOcrRequests,
      builder: (BuildContext context, int manualSerial, Widget? _) =>
          _buildGraphicSubtitleOcrOverlayWith(controller, manualSerial),
    );
  }

  Widget _buildGraphicSubtitleOcrOverlayWith(
    VideoPlayerController controller,
    int manualSerial,
  ) {
    return VideoGraphicSubtitleOcrOverlay(
      controller: controller,
      fit: videoFitModeToBoxFit(_videoFitMode),
      scope: appModel.prefsRepo.videoPauseOcrScope,
      manualRequestSerial: manualSerial,
      onEnableRequested: () => unawaited(_enablePauseOcrForGraphicSubtitles()),
      prepare: _prepareGraphicSubtitleOcr,
      touchLookup: _subtitleTouchLookup,
      onCharTap: (String sentence, int graphemeIndex, Rect globalRect) =>
          unawaited(
            _handleGraphicSubtitleOcrLookupTap(
              controller,
              sentence,
              graphemeIndex,
              globalRect,
            ),
          ),
      onUnavailable: _reportGraphicSubtitleOcrUnavailable,
      onError: (Object error, StackTrace stack) => ErrorLogService.instance.log(
        'VideoFushiPage.graphicSubtitleOcr',
        error,
        stack,
      ),
      // 暂停识别的状态标记落在顶栏下方（暂停时顶栏通常可见），不压画面下方的字幕。
      statusTopInset:
          MediaQuery.paddingOf(context).top +
          _videoButtonBarHeight +
          8 * _videoUiScale,
    );
  }

  /// 识别一次当前画面（反馈 X3ozgOAx8v，控制条按钮 / 快捷键 videoOcrFrame）：正在播放
  /// 就先暂停，再让暂停 OCR 覆盖层把这一帧当手动请求识别——不看「暂停时自动识别」范围
  /// （默认关）。网页站点后端没有 mpv 截帧，诚实提示不可用。
  void _ocrCurrentFrame() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (!controller.canCaptureFrame) {
      _showOsd(
        _driver.frameCaptureUnavailableMessage(
          t.video_ocr_frame_web_unsupported,
        ),
        icon: FushiIcons.ocr,
      );
      return;
    }
    if (controller.isPlaying) unawaited(controller.pause());
    _manualFrameOcrRequests.value++;
  }

  /// BUG-3339：暂停 OCR 默认关闭，用户在图片字幕帧的提示上点「开启」——只开到
  /// 「仅图片字幕」（提示只在图片字幕上出现，用户要的就是这一档）；要扩到所有视频去
  /// 设置里选。写完偏好重建本页，覆盖层拿到新 scope 后立即识别当前帧。
  Future<void> _enablePauseOcrForGraphicSubtitles() async {
    await appModel.prefsRepo.setVideoPauseOcrScope(
      VideoPauseOcrScope.graphicSubtitles,
    );
    if (mounted) setState(() {});
  }

  /// 图形字幕整轨转文字的进度卡（左上角、顶栏下方；没在跑时零尺寸）。进度经
  /// [_graphicSubtitleOcrJob] 推送，只重建卡片本身。
  Widget _buildGraphicSubtitleOcrProgressOverlay() {
    return Positioned.fill(
      child: SafeArea(
        child: ValueListenableBuilder<GraphicSubtitleOcrJobState?>(
          valueListenable: _graphicSubtitleOcrJob,
          builder:
              (
                BuildContext context,
                GraphicSubtitleOcrJobState? job,
                Widget? _,
              ) {
                final ThemeData theme = Theme.of(context);
                // 跟着顶栏显隐上下（[_followTopChrome]，与 OSD 同一口径）。
                return _followTopChrome(
                  (BuildContext context, double top, double _) => Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: EdgeInsets.only(left: 16, right: 16, top: top),
                      child: Theme(
                        data: theme.copyWith(
                          colorScheme: _videoChromeColorScheme(context),
                        ),
                        child: AnimatedSwitcher(
                          duration: fushiMotionDuration(
                            context,
                            FushiMotion.medium,
                          ),
                          switchInCurve: FushiMotion.enter,
                          switchOutCurve: FushiMotion.exit,
                          transitionBuilder:
                              (Widget child, Animation<double> animation) =>
                                  FadeTransition(
                                    opacity: animation,
                                    child: SlideTransition(
                                      position: Tween<Offset>(
                                        begin: const Offset(0, -0.15),
                                        end: Offset.zero,
                                      ).animate(animation),
                                      child: child,
                                    ),
                                  ),
                          child: job == null
                              ? const SizedBox.shrink()
                              : VideoGraphicSubtitleOcrProgressCard(
                                  state: job,
                                  onCancel: _cancelGraphicSubtitleOcr,
                                ),
                        ),
                      ),
                    ),
                  ),
                );
              },
        ),
      ),
    );
  }

  /// 图形字幕识别引擎：与漫画在线直读同一口径（引擎偏好 / Lens 上传同意 / AI 重读）。
  /// [language] 是字幕轨语言（`eng` / `jpn` 等，归一后给大模型当期望语言与可疑度
  /// 判据）；暂停帧查词不知道是哪条轨，传 null。
  Future<MangaStreamOcrSetup> _prepareGraphicSubtitleOcr(
    String workDirPath, {
    String? language,
    _GraphicOcrConsentGates? consent,
  }) {
    final String? trackLanguage = normalizeSubtitleLanguageCode(language);
    // 两个询问框（「默认交给 LLM」与 Lens 上传披露）都会夺走视频键盘焦点：
    // 套 guardOverlay，任何退出路径都把快捷键还给播放器。
    return prepareMangaStreamOcr(
      imageDirPath: workDirPath,
      engines:
          resolveMangaOcrWizardEngines(
            context: context,
            db: appModel.database,
            bookLanguage: trackLanguage,
          ).wrapDecideAiDefault(
            consent == null
                ? _focusOwnership.guardOverlay
                : (Future<void> Function() _) => consent.decideAiDefault(),
          ),
      preference: MangaOcrEnginePreferenceKey.fromKey(
        appModel.prefsRepo.mangaOcrEnginePreference,
      ),
      lensLanguage: appModel.prefsRepo.mangaOcrLanguageFor(
        bookLanguage: trackLanguage,
      ),
      confirmLensUpload: consent != null
          ? consent.confirmLensUpload
          : () async =>
                mounted &&
                await _focusOwnership.guardOverlay(
                  () => ensureGoogleLensDisclosure(
                    context,
                    scene: GoogleLensDisclosureScene.videoFrames,
                  ),
                ),
      aiContext: MangaAiOcrContext(
        source: MangaAiOcrSource.subtitle,
        title: _title,
        language: trackLanguage,
      ),
    );
  }

  void _reportGraphicSubtitleOcrUnavailable(
    GraphicSubtitleOcrUnavailableReason reason,
  ) {
    // 拒绝 Lens 上传是用户自己的选择，不再提示。
    if (reason == GraphicSubtitleOcrUnavailableReason.lensDeclined) return;
    _showOsd(t.manga_reader_ocr_unavailable, severity: ToastSeverity.error);
  }

  void _popNestedPopupAt(int index) {
    // Hide-and-keep the warm slot instead of clearing it, so its loaded WebView
    // survives for the next lookup (BUG-094): closing index 0 hides the warm
    // slot + drops children; closing a child drops from there up.
    // controller.dismissAt 已实现「index 0 保留并隐藏热槽 / 否则裁该层及之上」；
    // 这里额外清掉热槽 WebView 的选区（原 UI 副作用）。
    if (index <= 0 &&
        _popup.entries.isNotEmpty &&
        _popup.entries.first.isWarmSlot) {
      _popup.entries.first.webViewKey.webViewState?.clearSelection();
    }
    setState(() => _popup.dismissAt(index));
    final bool stackEmpty = !_hasVisiblePopup;
    // videoEnterCaret：光标跟随弹窗栈——还有可见层则跟到新顶层；全关且光标在弹窗
    // 面上则回落字幕主面（环留在原字符上，保持暂停继续选词）。
    if (_videoCaret.active) {
      if (!stackEmpty) {
        _videoCaret.onDictionaryStackChanged();
      } else if (_videoCaret.onPopup) {
        _videoCaret.setSurface(CaretSurface.video);
      }
    }
    // "Effectively empty" = no visible popup; the hidden warm slot doesn't block
    // resume. 浮层栈全关 = 页内查词这一份持有放手；选词光标 / 副屏查词还按着时不续播，
    // 由它们放手时续（[PlaybackHoldSet.release]）。
    if (stackEmpty) _playbackHolds.release(PlaybackHoldReason.lookup);
    // 浮层栈全空 = 查词结束，键盘所有权回到视频。浮层 WebView（原生控件）/遮罩
    // 夺走的焦点不会自动归还；这里与「恢复播放」共用同一个关栈汇聚点，覆盖点遮罩 /
    // 返回键 / Esc / 滑动全部关闭路径（TODO-040 ①「点了外面后快捷键失灵」的查词
    // 浮层分支）。
    if (stackEmpty) {
      // TODO-270 E：整条查词浮层栈关闭 = 一次「查词会话」结束，丢弃未制卡的多句草稿
      // （避免下次查词带着上次没用掉的累积句）。制卡成功已在 onMineEntry/onUpdateEntry
      // 清过，这里兜住「攒了几句但没制卡就关掉」的情况（与 reader onAllPopupsDismissed
      // 同语义；视频用 DictionaryPageMixin 没有该钩子，故在关栈汇聚点清）。点同句另一
      // 字 / 字幕条另一句切换查词走 _lookupAt(replaceStack)，栈不空，草稿不被清。
      _miningDraft.clear();
      _focusOwnership.reclaim(FocusReclaimCause.popupDismissed);
      // BUG-861：查词会话结束，复位悬停切词去重键，使关掉浮层后再次悬停同一字符能重查。
      _barrierHoverLastPos = Offset.zero;
      _barrierHoverLastSentence = '';
      _barrierHoverLastGrapheme = -1;
      _barrierHoverLastSpanStart = -1;
      // 悬停离开那条会话状态同在此收尾：会话已结束，来源标记与意图确认表都不该跨到下
      // 一次查词（否则上一轮悬停会话的标记会让下一次**点击**查词也被自动关掉）。
      _lookupOpenedByHover = false;
      _pointerOverLookupPopup = false;
      _hoverLeaveLastPos = Offset.zero;
      _cancelHoverLeaveResume();
    }
  }

  Widget _buildNestedPopupLayer(int index, Size screen) =>
      _buildNestedPopupLayerContent(index, screen);

  /// 指针进 / 出浮层的回报口：浮层盖在 barrier 之上，指针一进浮层 barrier 就收不到
  /// hover，单靠 barrier 分不清「移到浮层上」和「停在空白不动」。探针本身保持
  /// `opaque: false`，只订阅 enter/exit。
  ///
  /// 注意**不要**再写成「这样 barrier 就不会 exit」——补了 [lookupOverlayHitClaim]
  /// 之后浮层会认领命中，barrier 照样收 exit；无害的原因写在
  /// [_handlePointerLeftLookupSurface] 的文档里（同一次派发内 enter 立刻撤表）。
  ///
  /// BUG-2633：但 `opaque: false` 的 `MouseRegion` **会把整棵子树的命中结果翻成
  /// false**（`RenderMouseRegion.hitTest` = `super.hitTest && opaque`）——浮层矩形的
  /// 吸收层认领了命中也白认，根 Overlay 继续往下测到视频页，弹窗上滚滚轮就同时改
  /// 音量。故命中认领由外面这层 [lookupOverlayHitClaim] 承担，探针只管 hover。
  ///
  /// **必须经 [buildNestedPopupLayer] 的 wrapContent 挂在 [Positioned] 内部**：本层
  /// 顶层是 `Positioned`（BUG-135 屏外停靠），在它外面套 `MouseRegion` 会让
  /// ParentData 落不到 Stack 上——debug 抛 `Incorrect use of ParentDataWidget`、浮层
  /// 画到左上角，release 直接 TypeError。
  Widget _wrapPopupHoverProbe(Widget child) => lookupOverlayHitClaim(
    child: MouseRegion(
      opaque: false,
      onEnter: (PointerEnterEvent _) => _setPointerOverLookupPopup(true),
      onExit: (PointerExitEvent _) => _setPointerOverLookupPopup(false),
      child: child,
    ),
  );

  Widget _buildNestedPopupLayerContent(int index, Size screen) {
    return buildNestedPopupLayer(
      index: index,
      screen: screen,
      controller: _popup,
      wrapContent: _wrapPopupHoverProbe,
      onPush: (String text, Rect rect, List<FushiRubySpan> rubySpans, String _) {
        // 递归查词不属于某条字幕句：制卡例句仍用最近一次字幕句。
        // [rect] 已是中和后浮层坐标（父浮层 pos + WebView 局部 rect 叠出，均在同一
        // 真实视口空间），直接复用，无需任何缩放换算。
        // TODO-1190: return the matched char count so the mixin highlights the
        // clicked word in the parent card.
        return pushNestedPopup(
          query: text,
          selectionRect: rect,
          controller: _popup,
          autoRead: true,
          rubySpans: rubySpans,
        );
      },
      onPop: _popNestedPopupAt,
      // 词头 / 链接 / 汉字点击原地跳转也自动朗读，与上面嵌套查词的 autoRead 同口径。
      autoReadOnNavigate: true,
    );
  }

  /// BUG-3685：查词浮层跟随的路由——窗口模式是本页路由，全屏期间是全屏路由（与键盘
  /// 所有者同一口径）。别的路由（反馈 / 设置等整页、
  /// 根导航上的对话框）压上来时它不再是栈顶，[DictionaryPageMixin] 据此把浮层停靠屏外、
  /// 撤掉整屏 barrier；查词会话与「因查词暂停」原样保留，回到本页即复原。
  /// 本页所在路由，在 [didChangeDependencies]（element 仍 active）里取：[lookupOwnerRoute]
  /// 由根 Overlay 浮层在它自己的 build 里读，那时本页可能已 deactivate（换宿主 / 卸载
  /// 的同一帧），不能再从本页 context 往上找。
  ModalRoute<Object?>? _ownerRoute;

  @override
  ModalRoute<Object?>? get lookupOwnerRoute {
    if (!mounted) return null;
    return _videoFullscreenActive ? _videoFullscreenRoute : _ownerRoute;
  }

  /// [LookupOwnerRouteProbe] 回报宿主路由栈顶状态变了：帧后刷新根 Overlay 浮层 entry
  /// （它只在自己 build 时读 [lookupOwnerRoute]）。探针回调发生在 build 阶段，不能同步
  /// 刷新——与 [_buildVideoBody] 每帧的同步走同一个帧后收口。
  void _onLookupOwnerRouteChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPopupOverlay());
  }

  /// 把查词浮层栈同步到根 Overlay：栈非空且未插入则插入、栈空则移除、否则
  /// `markNeedsBuild` 刷新。在 [build] 的 post-frame 调，使根 Overlay 总是反映
  /// 当前栈（[DictionaryPageMixin] 的 push/pop 都走 `setState` → 重 build → 本同步）。
  ///
  /// 用根 Overlay（而非本页 `Stack`）的原因：media_kit 全屏是推到根 navigator 的独立
  /// 路由，本页 `Stack` 会被全屏路由盖住；根 Overlay 浮在所有路由之上，窗口/全屏统一。
  void _syncPopupOverlay() {
    if (!mounted) return;
    // BUG-1798：把浮层栈的「占着指针」真值推给门控 notifier。这里是栈 push/pop/搜索态变化的
    // 唯一收口（[DictionaryPageMixin] 各路径都 setState → 重 build → post-frame 调本方法），
    // 故也是唯一写入点。[ValueNotifier] 自带同值去重，每帧调用不会产生多余通知；值真变时其
    // 监听（[_applyControlsVisibilityFromMediaKit]）重跑光标策略，弹窗一开光标即恢复可见。
    _lookupOverlayActive.value = _hasVisiblePopup || _popup.isSearchingUi;
    if (_popup.entries.isEmpty) {
      final OverlayEntry? entry = _popupOverlayEntry;
      if (entry != null) {
        removeAndDisposeOwnedOverlayEntry(entry);
        _popupOverlayEntry = null;
      }
      return;
    }
    if (_popupOverlayEntry != null) {
      _popupOverlayEntry!.markNeedsBuild();
      return;
    }
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final OverlayEntry entry = OverlayEntry(builder: _buildPopupOverlay);
    _popupOverlayEntry = entry;
    overlay.insert(entry);
  }

  /// 根 Overlay 里的查词浮层栈内容：透明遮罩（点击关栈）+ 各层 [DictionaryPopupLayer]。
  ///
  /// 根 Overlay 在 [FushiAppUiScale] 的 `FittedBox` 之内＝缩放后的小画布，浮层 WebView
  /// 在此栅格化再被拉大会字糊（BUG-051）。用 [FushiAppUiScaleNeutralizer] 把整棵浮层
  /// 子树中和回真实视口尺寸、净缩放=1，WebView 按原生密度渲染＝清晰。中和后 `screen`
  /// （内层 [LayoutBuilder] 约束）即真实视口，与 [_lookupAt] 直接传入的 `localToGlobal`
  /// 屏幕 rect 同坐标系（净变换=1），定位自洽。
  Widget _buildPopupOverlay(BuildContext overlayContext) {
    // 这个 entry 插在根 Overlay（跨路由生存，比本页 State 活得久）。退出视频 / 退全屏
    // 时根 Overlay 可能在本 State 已 deactivate/dispose 之后重建此 entry——彼时再读
    // State 的 `context` / `appModel`(ref.read) 会抛异常 → Flutter ErrorWidget 红屏
    // （用户报「退视频红屏」）。故：State 失效就不渲染浮层；Theme 也改用 entry 自己的
    // `overlayContext`（与本 entry 同寿命）而非借用更短命的 State `context`。
    if (!mounted || _overlayInert) return const SizedBox.shrink();
    // BUG-2953：浮层自带导航层，弹窗里唤出的右键「查词 / 复制」菜单与顶栏溢出菜单
    // 推进它而不是根 Navigator——否则菜单被 Overlay.rearrange 压到本 entry 之下。
    return LookupOverlayNavigator(
      child: FushiAppUiScaleNeutralizer(
        child: Theme(
          data: appModel.overrideDictionaryTheme ?? Theme.of(overlayContext),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              // LayoutBuilder 的 builder 在 layout 阶段运行，可能晚于本 State 的 deactivate
              // （退视频/退全屏同帧）；此刻读 appModel(ref.read)/mixinTheme 会做失效祖先查找
              // 抛异常红屏（BUG-121）。销毁期标志置位则空渲染兜底。
              if (!mounted || _overlayInert) return const SizedBox.shrink();
              final Size screen = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              return Stack(
                // BUG-135: 隐藏热槽被停到屏幕右外侧（buildNestedPopupLayer），默认
                // Clip.hardEdge 会把它裁掉 → 原生 WebView 可能不再渲染、丢失预热。用
                // Clip.none 让它在屏外照常栅格化保持温热（不盖任何控件）。
                clipBehavior: Clip.none,
                children: <Widget>[
                  // Dismiss barrier while a popup is visible OR a lookup is
                  // searching (搜索→就绪才显示：搜索期浮层还没显示，barrier 仍要拦点击
                  // 并支持点同句另一字切换查词)。仅剩隐藏热槽时不拦，放行给视频。
                  //
                  // BUG-1327：对话框期间（[lookupPopupHiddenByDialog]）连 barrier 一起撤，
                  // 否则它把落在对话框上的点击吃掉、还判成「点弹窗外面」清整栈。判据收口在
                  // [shouldShowLookupDismissBarrier]（三个根 Overlay 表面共用）。
                  if (shouldShowLookupDismissBarrier(
                    hasVisiblePopup: _hasVisiblePopup,
                    isSearching: _popup.isSearchingUi,
                    hiddenByDialog: lookupPopupHiddenByDialog,
                  ))
                    Positioned.fill(
                      // BUG-861：barrier 转发 hover——首弹后 barrier 盖住字幕，字幕盒
                      // MouseRegion 收不到 hover，此处是「按住 Shift 连续切换查词」唯一
                      // 还能接 hover 的入口（与 reader onDismissBarrierHover 同语义）。
                      //
                      // BUG-1757：barrier 收口成唯一原语 [LookupDismissBarrier]，
                      // 横拖走它内部不入竞技场的 Listener 旁路 + 可单测的判轴。
                      // 外面这层 [MouseRegion] 只为补「指针移出**整个窗口**」这一路：
                      // 那种情况下 barrier 一个 hover 事件都不会再来，只靠
                      // [_evaluateHoverLeave] 会永远等不到判定、视频卡在暂停。
                      // （移到浮层上也会 exit，为什么无害见
                      // [_handlePointerLeftLookupSurface]。）
                      //
                      // BUG-2633：`opaque: false` 的 MouseRegion 会把 barrier 认领的
                      // 命中翻成 false（见 [lookupOverlayHitClaim]），滚轮 / 指针就穿到
                      // 视频页——外面必须再包一层认领命中的壳，barrier 才真的是 barrier。
                      child: lookupOverlayHitClaim(
                        child: MouseRegion(
                          opaque: false,
                          onExit: (PointerExitEvent _) =>
                              _handlePointerLeftLookupSurface(),
                          child: Listener(
                            onPointerDown: (PointerDownEvent event) =>
                                _barrierPointerKind = event.kind,
                            // 触摸长按 / 双击字幕换词（设成单击触发时不收指针）。
                            child: RawGestureDetector(
                              gestures: subtitleTouchLookupGestures(
                                touch: _barrierTouchLookup,
                                lookupAt: _barrierTouchLookupAt,
                              ),
                              child: LookupDismissBarrier(
                                // onTapDismiss 带坐标：点到同句另一个字幕字符时切换查词并
                                // 保持暂停，点其它区域才 dismiss + 恢复（见 _onDismissBarrierTap）。
                                onTapDismiss: _onDismissBarrierTap,
                                // TODO-1052：水平拖过阈关一层（_popNestedPopupAt，逐层关）。
                                onSwipeDismiss: _dismissTopNestedPopup,
                                swipeEnabled: ReaderFushiSource
                                    .instance
                                    .enableSwipeToClose,
                                // BUG-2770：触摸半边未设置时所有平台默认开。
                                touchSwipeEnabled: ReaderFushiSource
                                    .instance
                                    .enableTouchSwipeToClose,
                                sensitivity: ReaderFushiSource
                                    .instance
                                    .dismissSwipeSensitivity,
                                shortcutSurface: dictionaryPopupInputSurface,
                                onPointerHover: _onDismissBarrierHover,
                                // BUG-1995：指针在**浮窗之外**按侧键时唯一还能接到事件的
                                // 地方（barrier 命中行为 opaque，页面根 Listener 收不到）。
                                onNonPrimaryButtonDown:
                                    onDismissBarrierNonPrimaryButton,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  // 搜索期加载占位卡（与书内同观感：就绪才显示真正浮层）。
                  if (_popup.isSearchingUi && _popup.pendingRect != null)
                    buildPopupLoadingPlaceholder(
                      rect: _popup.pendingRect!,
                      screen: screen,
                    ),
                  for (int i = 0; i < _popup.entries.length; i++)
                    _buildNestedPopupLayer(i, screen),
                  ...buildParkedRealmLayers(screen: screen, controller: _popup),
                  // 竖屏查词卡的拖动条（拍板台 P9AS-fvjJh）：卡片是原生 WebView，
                  // 拖动条是卡片上沿外的 Flutter 层。对话框期间随卡片一起撤。
                  if (lookupHostForcesBottomDock &&
                      _hasVisiblePopup &&
                      !lookupPopupHiddenByDialog)
                    _buildPortraitLookupDragHandle(
                      screen,
                      Theme.of(context).colorScheme,
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 制卡（覆写 [DictionaryPageMixin.onMineEntry]）：在词典 [fields]（已含单词
  /// 发音 `{audio}`、例句字段等）基础上，注入视频专属上下文——当前帧截图
  /// coverPath（→`{book-cover}`）+ 当前字幕 cue 的音频片段（裁**当前选中音轨**）
  /// sasayakiAudioPath（→`{sentence-audio}`）+ 例句 sentence。复用现有 Anki 字段。
  /// 方法体搬到 [_VideoLookupMining] part（TODO-590 batch14），@override 留瘦转发器。
  @override
  Future<MinePopupResult> onMineEntry(Map<String, String> fields) =>
      _onMineEntryImpl(fields);

  /// 制卡后「关闭弹窗、不续播」（拍板台 8ldy3d8XFA）：撤掉查词暂停标记，随后
  /// [_popNestedPopupAt] 关栈时就不续播。卡照旧在后台落地（反馈 OeS0m8tLHc，见
  /// [resolveVideoMineDispatch]），弹窗关不关、续不续播由视频模块的「制卡后行为」定，
  /// 默认「关闭并续播」。
  @override
  void dropLookupPauseMark() => _playbackHolds.surrender();

  /// 用户明确要「暂停」（暂停键 / 控制通道的 pause，不是播放暂停切换）：查词等正按着
  /// 播放时播放器已经停着，这一下只表达「别再替我播起来」。
  void _pauseByUser() {
    _playbackHolds.surrender();
    unawaited(_controller?.pause() ?? Future<void>.value());
  }

  /// mixin 的纯字段制卡 / 覆盖（不带视频媒体）。网页档没有锚点 cue 时的退路：extension
  /// 里调不到 `super`，经这两个转发器。
  Future<MinePopupResult> _mineFieldsOnly(Map<String, String> fields) =>
      super.onMineEntry(fields);

  Future<MinePopupResult> _updateFieldsOnly(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => super.onUpdateEntry(note, fields);

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(isCurrent, capture: _captureMiningInputs);

  /// 换集时会话随页面参数传过来，不一定在路由上。
  @override
  SourceReviewSession? get miningReviewSession => _sourceReviewSession;

  @override
  Future<QueuedOverwriteReply> onQueueOverwrite(Map<String, String> fields) =>
      _onQueueOverwriteImpl(fields);

  @override
  Future<MinePopupResult> onMinedCardAction(
    Map<String, String> fields, {
    bool openChooser = false,
  }) => _sourceReviewSession != null
      ? onMineEntry(fields)
      : super.onMinedCardAction(fields, openChooser: openChooser);

  Future<MineOutcome> _mineSourceReview(
    SourceReviewSession session, {
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => runWithLookupPopupHidden(
    () => session.mine(rawPayloadJson: rawPayloadJson, context: context),
  );

  /// TODO-270 D：覆盖「最新制的那张卡」（[note] 句柄）。视频页覆写了 [onMineEntry] 绕过
  /// mixin，故覆盖路径也在本页复用视频媒体链路（GIF 封面 + 区间音频），按 id 真实
  /// 覆盖而非删旧建新（[_mineVideoCard] 的 `updateNote` 分支）。覆盖同样吃多句合一
  /// 草稿（合并卡=一张卡，天然吃覆盖，与 270-D 正交）；覆盖成功后清空草稿。
  /// 方法体搬到 [_VideoLookupMining] part（TODO-590 batch14），@override 留瘦转发器。
  @override
  Future<MinePopupResult> onUpdateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => _onUpdateEntryImpl(note, fields);

  /// 退出/返回汇聚点：前台浮层还开着就先关一层（逐级退出），一层都没开才发起落库
  /// 并 pop 路由。[PopScope]、Escape 快捷键、手柄 B、以及**屏幕上的返回箭头
  /// 按钮**（[_activateVideoControlItem] 的 [VideoControlItem.back]）共用同一份层级表
  /// [_dismissTopForegroundLayer]，四条通道行为一致。
  ///
  /// BUG-2119：落库与 pop 之间**不再有 await**。此前是 `await flushPosition()` 再
  /// `nav.pop()`，等于把「能不能离开视频页」押在一次数据库写入成功上——写入抛错
  /// 或永不完成（连接被一条 `SQLITE_BUSY` 后未 reset 的写语句毒化，之后每次 COMMIT
  /// 都抛「SQL statements in progress」）时，四条退出通道一起失灵，用户被锁在页里。
  /// 现在走 [exitAfterPersist]：同步发起落库（drift 请求已排进队列，后续页面读同一
  /// 行排在它之后），随即无条件 pop，落库失败只记 [ErrorLogService]。
  ///
  /// 「返回箭头也逐级退一层」是 BUG-1862 的**有意**取舍，不是顺带的副作用：收敛的意义
  /// 就是「返回上一级」只有一份语义，不为屏幕按钮再开第二套。用户可见变化：push-aside
  /// 字幕跳转列表打开时控制条与 rail 仍可见可用（BUG-371），此时点返回箭头**改前退出
  /// 视频页、改后先关字幕列表**。
  ///
  /// BUG-1862：此前本方法只关词典浮层，逐级退出的其余五层（控制布局编辑态 / 字幕跳转
  /// 列表 / 剧集列表 / 设置侧栏 / 沉浸锁）只写在 Escape 快捷键回调里，于是两条路径根本
  /// 不一致。而那份快捷键表装在 media_kit controls 子树内的 [CallbackShortcuts] 上
  /// （media_kit `material_desktop.dart`），本页自建的 overlay（[_buildVideoSidePanelOverlay]
  /// 等）在 controls builder 的 Stack 里是它的**兄弟**、不是后代——侧栏一打开就把键盘
  /// 焦点领进自己（`PanelFocusScope`），Esc 便绕过整张表冒泡到全局 back →
  /// `Navigator.maybePop` → 本页 [PopScope] → 本方法 → 直接 pop 整页。用户看到的就是
  /// 「设置侧栏开着按 Esc，视频页退了、侧栏没关」。Android 系统返回键与手柄 B 走同一条
  /// [PopScope] 路径，症状相同。层级判定收敛到 [_dismissTopForegroundLayer] 单点后，
  /// 键盘 / 系统返回 / 手柄三条输入通道共用同一份语义，不再各写一份。
  Future<void> _handleBackOrExit() async {
    if (_dismissTopForegroundLayer()) return;
    // 原盘会话：菜单阶段控制栏收着时「返回」只把它呼出来，开着时才真退出（回详情页）；
    // 正片阶段「返回」回盘菜单，不退整个会话（全屏那一级在全屏路由里先退过了）。
    if (_discSessionShowBarOnBack()) return;
    if (_discSessionReturnToMenuOnBack()) return;
    _exitVideoPage();
  }

  /// 关掉本页：先持久化进度 / 报远端停播，再 pop（同步判定，退出路径不 await，BUG-2119）。
  /// 网页站点后端离开观看页回浏览器时也走这里（`_exitWebToBrowser`，它先把压在本页上面的
  /// 路由弹掉，pop 到的才是本页）。
  void _exitVideoPage() {
    final NavigatorState nav = Navigator.of(context);
    final VideoPlayerController? controller = _controller;
    // 这一程收尾（[VideoEpisodeSession.close]）：同步释放流 → 补记断点 → 上报停止，
    // 身份与位置此刻定下。
    final Future<void> closing = _episodeSlot.current.close(
      positionMs: controller?.persistablePositionMs,
      flush: (EpisodeIdentity _, int? _) =>
          controller?.flushPosition() ?? Future<void>.value(),
    );
    exitAfterPersist(
      // 收尾在 pop / dispose 之后才跑完：登记进 [_remoteTeardown]，本页自建的客户端
      // 等它用完再关（BUG-5012）。
      persist: () => _remoteTeardown.track(() => closing),
      exit: nav.pop,
      onPersistError: (Object error, StackTrace stack) => ErrorLogService
          .instance
          .log('VideoFushiPage.exitFlushPosition', error, stack),
    );
  }

  /// External links must finish the old media session before opening another
  /// one. A persistence failure cancels navigation without losing this page.
  void _registerExternalNavigation() {
    ExternalMediaNavigation.instance.register(
      this,
      _closeForExternalNavigation,
      videoUid: () => _driver.externalNavigationVideoUid,
      isSourceReview: () => _sourceReviewActive,
      returnToReading: (_sourceReviewSession ?? widget.sourceReviewSession)
          ?.onReturnToReading,
      ownsRoute: _ownsRouteForExternalNavigation,
    );
  }

  /// 本页路由，或全屏时 media_kit 压在它上面的全屏路由——两者都由
  /// [_closeForExternalNavigation] 收掉。
  bool _ownsRouteForExternalNavigation(Route<dynamic> route) {
    if (!mounted) return false;
    if (identical(ModalRoute.of(context), route)) return true;
    final BuildContext? controlsContext = _videoControlsContext;
    return controlsContext != null &&
        controlsContext.mounted &&
        identical(ModalRoute.of(controlsContext), route);
  }

  Future<bool> _closeForExternalNavigation() async {
    if (!mounted || _videoFullscreenTransitioning) return false;
    final NavigatorState navigator = Navigator.of(context);
    final ModalRoute<dynamic>? route = ModalRoute.of(context);
    final BuildContext? controlsContext = _videoControlsContext;
    final bool fullscreen =
        controlsContext != null &&
        controlsContext.mounted &&
        isFullscreen(controlsContext);
    // A dialog may own the top route. Popping it would leave this video alive
    // and wait forever for its completed future, locking external navigation.
    if (route == null ||
        (!route.isCurrent &&
            !(controlsContext != null &&
                fullscreen &&
                ModalRoute.of(controlsContext)?.isCurrent == true))) {
      return false;
    }
    while (_dismissTopForegroundLayer()) {}
    _cancelAutoAdvanceCountdown();
    final VideoPlayerController? controller = _controller;
    // 要关的是此刻这一程；导航途中被取消时它留着、流仍可用。
    final VideoEpisodeSession session = _episodeSlot.current;
    try {
      await controller?.pause();
      try {
        await controller?.flushPosition();
      } finally {
        final int? positionMs = controller?.persistablePositionMs;
        if (positionMs != null) {
          await session.reportRemoteStopped(positionMs);
        } else {
          await session.detachRemote();
        }
      }
      if (controlsContext != null && fullscreen && controlsContext.mounted) {
        await _exitVideoFullscreen(controlsContext);
      }
      await _driver.leaveWindowFullscreen();
      if (!mounted) return true;
      if (!route.isCurrent) return false;
      // 导航到此才确定要关本页：上面任一处取消导航，本页留下且流仍可用（BUG-4461）。
      session.releaseRemote();
      await _watchTracker?.stop();
      navigator.pop();
      await route.completed;
      return true;
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'VideoFushiPage.externalNavigation',
        error,
        stack,
      );
      return false;
    }
  }

  /// 逐级退出的**唯一**层级表（BUG-1862）：从最前台到最后台关掉一层并返回 true；一层
  /// 都没开返回 false，调用方这才可以真正退全屏 / 退页。
  ///
  /// 顺序判据本身在纯函数 [topVideoForegroundLayer]（`video_foreground_layers.dart`）里，
  /// 可直接单测；本方法只负责「读页面状态 → 查表 → 执行对应关闭动作」，不再自带顺序。
  /// push-aside 字幕列表（TODO-314）、剧集列表（TODO-638）与侧栏是三条独立可见性，
  /// 分别关闭。控制按钮 popover（音量 / 倍速轻浮层）点击打开那次会被 pin 住常驻，
  /// 必须一并进表——漏掉它就是「pinned popover 开着按 Esc，页面退了、浮层还在」，
  /// 与 BUG-1862 的原始症状同形。
  bool _dismissTopForegroundLayer() {
    final VideoForegroundLayer? layer = topVideoForegroundLayer(
      hasVisibleDictionaryPopup: _hasVisiblePopup,
      subtitleBrowserOpen: _subtitleBrowser.isShown,
      controlEditActive: _videoControlEditMode.value,
      controlPopoverOpen: _videoControlPopover.value != null,
      subtitleListVisible: _subtitleListVisible.value,
      episodeListVisible: _episodeListVisible.value,
      sidePanelOpen: _videoSidePanel.value != null,
      immersiveLocked: _immersiveLocked.value,
    );
    switch (layer) {
      case null:
        return false;
      case VideoForegroundLayer.dictionaryPopup:
        _popNestedPopupAt(_topVisiblePopupIndex);
      case VideoForegroundLayer.subtitleBrowser:
        // 制卡卡片先收，再收整页。
        if (_subtitleBrowserMine.value != null) {
          _subtitleBrowserMine.value = null;
        } else {
          _subtitleBrowser.close();
        }
      case VideoForegroundLayer.controlEdit:
        _hideVideoControlEditOverlay(revealControls: false);
      case VideoForegroundLayer.controlPopover:
        _hideControlPopover();
      case VideoForegroundLayer.subtitleList:
        _toggleSubtitleJumpList();
      case VideoForegroundLayer.episodeList:
        _closeEpisodeList();
      case VideoForegroundLayer.sidePanel:
        _hideVideoSidePanel();
      case VideoForegroundLayer.immersiveLock:
        _toggleImmersiveLock();
    }
    return true;
  }

  /// BUG-924：关掉当前顶层可见词典浮层（复用 [_handleBackOrExit] / [_onDismissBarrierTap]
  /// 同款逐层关调用，index 0 保留隐藏热槽 BUG-092）。键盘 / 手柄 / 裸空格三条输入通道在
  /// 浮层可见时统一调它先关浮层。
  void _dismissTopVisiblePopup() => _popNestedPopupAt(_topVisiblePopupIndex);

  /// BUG-1269：上面那三条输入通道全部走 Flutter 焦点，而词典浮层是**纯原生 WebView**
  /// ——点词后浮层就贴在光标旁，指针一落上去，键盘与鼠标事件就只存在于浮层 DOM 里，
  /// 这三条通道一条都收不到。于是「视频里关不掉词典」在浮层持焦时原样复发（BUG-924
  /// 只修好了 Flutter 持焦的那一半）。让浮层自己把这些输入交回来。
  @override
  ShortcutSurface? get dictionaryPopupInputSurface => ShortcutSurface.video;

  // 视频页读 popupMineEntry 的键盘绑定派发制卡（video_player_shortcuts.dart）。
  @override
  ShortcutAction? get dictionaryPopupMineShortcutAction =>
      ShortcutAction.popupMineEntry;

  /// 与 [guardVideoShortcutsWithPopupDismiss] 同语义：浮层可见时**任一**已映射的视频
  /// 快捷键都先关顶层浮层。故整份 video scope 都要转发——弹窗内动作
  /// （dictionaryPopup scope 的切词条 / 制卡）由 [dictionaryPopupInputSpecFor] 统一减掉，
  /// 不会被抢走，与守卫把制卡键排在守卫之外是同一条边界。
  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions => <ShortcutAction>{
    ...ShortcutAction.actionsForScope(ShortcutScope.video),
    // 「返回上一级」（默认 Esc / Alt+←）：浮层持焦时按它必须关浮层。它在
    // universal scope，不在 video 组里，漏掉就等于 BUG-1269 那半边重开。
    ShortcutAction.globalBack,
  };

  /// BUG-1995 的另一半：指针落在**浮窗矩形之外**按下鼠标非主键。
  ///
  /// 浮层可见时，那片区域被根 Overlay 的 [LookupDismissBarrier] 完全占住
  /// （`Positioned.fill` + 叶子 `ColoredBox`，命中行为 opaque），页面根的
  /// [Listener]（[_handleVideoPointerDown]）因此收不到任何指针事件——所以
  /// 「侧键压在浮窗上能关、把鼠标移开一点就关不掉」。这里把 barrier 上的那一半
  /// 接回**同一个**落地入口。
  ///
  /// 判据与弹窗表面那条路逐字相同：同一个 [dictionaryPopupInputSpec]（已减去
  /// dictionaryPopup scope 自己占用的按钮）、同一个 [dictionaryPopupPointerToken]
  /// 折 token、同一个 [onDictionaryPopupInputToken] 落地（含选词光标分流）。
  /// 两个表面共用一份判据，就不可能再出现「一半能用一半不能用」。
  ///
  /// 与弹窗表面天然互斥：barrier 只在弹窗矩形之外可命中（弹窗层在同一个 Stack 里
  /// 排在 barrier 之后＝更靠上），同一次按下不会两条路各触发一次。
  // 落地实现已上提到 [DictionaryPageMixin.onDismissBarrierNonPrimaryButton]：其余
  // 四个 barrier 宿主（阅读器基类 / 首页词典 / texthooker / 网页视频）此前都没接，
  // 症状同为「侧键压在浮窗上能关、移开一点就关不掉」。三行完全相同的实现留在各页 =
  // 下一个宿主照旧漏接，故收成一份，本页不再覆写。

  /// 视频的语义是「关**顶层**浮层」（逐层关，保留隐藏热槽 BUG-092），不是清整栈，
  /// 故不走基类默认的 `clearDictionaryResult()`，改用与守卫完全同一个执行体。
  @override
  bool onDictionaryPopupInputToken(String token) {
    // 按视频页分派计划解析（含「返回上一级」），与页面派发同一张表。
    final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
      registry: appModel.shortcutRegistry,
      token: token,
      surface: ShortcutSurface.video,
    );
    if (hit == null) return false;
    // 弹窗自己的键（词条导航 / 制卡 / 发音）已在弹窗上执行，不再当「任一键关浮层」。
    if (hit.ranOnPopup) return true;
    final ShortcutAction action = hit.action;
    // videoEnterCaret：选词光标激活期不再「任一键先关浮层」（那会把正在手柄导航
    // 的弹窗关掉）；Enter=对光标查词/激活、Esc=光标语义退层，其余吞掉。
    if (_handleCaretPopupInputToken(action)) return true;
    _dismissTopVisiblePopup();
    return true;
  }

  /// TODO-1342：视频播放器动作回调集合的单一构造点。键盘
  /// （[buildVideoPlayerShortcutsFromRegistry]）与手柄（[_handleVideoGamepadButton]
  /// 经 [videoActionCallbacks]）共用同一份 [VideoPlayerShortcutActions]，保证两条输入
  /// 通道命中完全一致的执行体（含 [_runWhenImmersiveAllowsShortcuts] 沉浸门控与控制
  /// 条唤醒），不产生两套语义、不引入手柄专属特例分支。
  ///
  /// 「上一句字幕」在所有输入上同一语义（恒跳句，反馈 yNNhNgXm_M 删掉了键盘 Ctrl+←
  /// 「太远退 3 秒」的特例，BUG-3339 的手柄 / 键盘分叉也随之消失）。
  VideoPlayerShortcutActions _buildVideoShortcutActions(
    VideoPlayerController controller,
  ) {
    // 这一来源服务不了的动作诚实 no-op（网页档：要 libmpv 的逐帧 / 小窗 / 着色器对比；
    // 截图与上 / 下一章站点能服务，BUG-5417）。按下那一刻问 driver
    // （[_VideoPlaybackDriver.supportsShortcutAction]）。
    VoidCallback sourceGated(ShortcutAction action, VoidCallback run) => () {
      if (_driver.supportsShortcutAction(action)) run();
    };
    return VideoPlayerShortcutActions(
      togglePlayPause: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(controller.playOrPause()),
      ),
      play: () =>
          _runWhenImmersiveAllowsShortcuts(() => unawaited(controller.play())),
      pause: () => _runWhenImmersiveAllowsShortcuts(_pauseByUser),
      // Ctrl+←/→ = 上/下一句字幕（TODO-090）：有 cue 时恒跳到相邻上 / 下一句开头（不论
      // 离得多远，反馈 yNNhNgXm_M），无 cue 时当回退 / 前进 seekSeconds 秒。
      // 键盘 / 手柄跳句只**续命**控制条、不唤起（BUG-2030）：控制条本就在显示时连按跳句
      // 不该让它 2 秒消失（BUG-176 ②/BUG-215 的诉求），但它隐藏时按快捷键也不该把底栏弹
      // 出来 + 顶一次字幕（用户报「快捷键上下句字幕会弹出 OSC」）。两者的分界就是
      // [_keepControlsAliveIfVisible]。底栏按钮 / 双击那条路径仍走 _pokeControlsVisible
      // （见 [_skipCueAndPokeControls]）——那时用户的手就在控制条上。
      previousSubtitle: () {
        _runWhenImmersiveAllowsShortcuts(() {
          _keepControlsAliveIfVisible();
          unawaited(
            controller.skipToPrevCueOrSeekBack(
              seekSeconds: _asbConfig.seekSeconds,
            ),
          );
        });
      },
      nextSubtitle: () {
        _runWhenImmersiveAllowsShortcuts(() {
          _keepControlsAliveIfVisible();
          // 无字幕时前进 seekSeconds 秒、有字幕时跳下一句，决策集中在
          // [skipToNextCueOrSeekForward]（与 previousSubtitle 的
          // skipToPrevCueOrSeekBack 对称，TODO-073）。
          unawaited(
            controller.skipToNextCueOrSeekForward(
              seekSeconds: _asbConfig.seekSeconds,
            ),
          );
        });
      },
      // 普通 ←/→ = 时间 seek（±seekSeconds 秒，TODO-090），与 J/A·I/D 同语义。
      seekBackward: () => _runWhenImmersiveAllowsShortcuts(() {
        _keepControlsAliveIfVisible();
        unawaited(_seekFromShortcut(controller, -_asbSeekMs));
      }),
      seekForward: () => _runWhenImmersiveAllowsShortcuts(() {
        _keepControlsAliveIfVisible();
        unawaited(_seekFromShortcut(controller, _asbSeekMs));
      }),
      // Shift+←/→ = 长步进（±longSeekSeconds 秒），其余语义同短步进。
      longSeekBackward: () => _runWhenImmersiveAllowsShortcuts(() {
        _keepControlsAliveIfVisible();
        unawaited(_seekFromShortcut(controller, -_asbLongSeekMs));
      }),
      longSeekForward: () => _runWhenImmersiveAllowsShortcuts(() {
        _keepControlsAliveIfVisible();
        unawaited(_seekFromShortcut(controller, _asbLongSeekMs));
      }),
      showMediaInfo: sourceGated(
        ShortcutAction.videoMediaInfo,
        () => _runWhenImmersiveAllowsShortcuts(() {
          unawaited(
            showAppDialog<void>(
              context: context,
              builder: (BuildContext ctx) => FushiAlertDialog(
                title: Text(t.video_specs_title),
                content: VideoPlaybackSpecs(
                  read: () async =>
                      mounted && identical(controller, _controller)
                      ? controller.readPlaybackInfo()
                      : null,
                ),
                actions: <Widget>[
                  FushiTextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: Text(t.dialog_close),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
      toggleShaderCompare: sourceGated(
        ShortcutAction.videoToggleShaderCompare,
        () => _runWhenImmersiveAllowsShortcuts(
          () => unawaited(_toggleShaderCompare()),
        ),
      ),
      volumeUp: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_adjustVolume(_volumeStep)),
      ),
      volumeDown: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_adjustVolume(-_volumeStep)),
      ),
      toggleMute: () =>
          _runWhenImmersiveAllowsShortcuts(() => unawaited(_toggleMute())),
      speedUp: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_adjustSpeed(_speedStep)),
      ),
      speedDown: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_adjustSpeed(-_speedStep)),
      ),
      resetSpeed: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_setShortcutSpeed(1.0)),
      ),
      // 没有松开沿的入口（鼠标侧键、屏幕自定义按钮）的按住临时倍速：退化成按一下
      // 开 / 再按恢复。键盘（_handleHoldSpeedKey）与手柄（_handleHoldSpeedGamepadEdge）
      // 有松开沿，都不经此表（BUG-3330）。
      toggleHoldSpeed: () => _runWhenImmersiveAllowsShortcuts(_toggleHoldSpeed),
      previousFrame: sourceGated(
        ShortcutAction.videoPreviousFrame,
        () => _runWhenImmersiveAllowsShortcuts(
          () => unawaited(controller.frameStep(forward: false)),
        ),
      ),
      nextFrame: sourceGated(
        ShortcutAction.videoNextFrame,
        () => _runWhenImmersiveAllowsShortcuts(
          () => unawaited(controller.frameStep(forward: true)),
        ),
      ),
      // 网页档也走 [_saveScreenshot]：非 DRM 站点（YouTube 等）的帧由页面 canvas 截，与暂停
      // OCR 同一条链路；截不到（Netflix DRM）时它给 OSD 说明，而不是静默 no-op（BUG-5417）。
      // 同样过 sourceGated：网页档能不能截图只认 [videoWebBackendSupportsShortcutAction] 一处。
      screenshot: sourceGated(
        ShortcutAction.videoScreenshot,
        () => _runWhenImmersiveAllowsShortcuts(
          () => unawaited(_saveScreenshot(withSubtitles: false)),
        ),
      ),
      screenshotSubtitled: sourceGated(
        ShortcutAction.videoScreenshotSubtitled,
        () => _runWhenImmersiveAllowsShortcuts(
          () => unawaited(_saveScreenshot(withSubtitles: true)),
        ),
      ),
      // 网页档也走 [_ocrCurrentFrame]：它会给 OSD 说明不可用，而不是静默 no-op。
      ocrFrame: () => _runWhenImmersiveAllowsShortcuts(_ocrCurrentFrame),
      toggleFullscreen: () => _runWhenImmersiveAllowsShortcuts(() {
        final BuildContext? ctx = _videoControlsContext;
        if (ctx != null && ctx.mounted) {
          unawaited(_toggleVideoFullscreen(ctx));
        }
      }),
      // 'W' = 进/出小窗模式（桌面无边框置顶小窗 / Android 系统画中画）。沉浸锁下
      // 与其它视频键同待遇（锁着就不响应），见 [_runWhenImmersiveAllowsShortcuts]。
      toggleMiniWindow: sourceGated(
        ShortcutAction.videoToggleMiniWindow,
        () => _runWhenImmersiveAllowsShortcuts(
          () => unawaited(_toggleVideoMiniWindow()),
        ),
      ),
      // 'Shift+M' = 小窗里唤出 / 收起那套自绘 chrome（顶部拖动带 + 退出钮、居中三键）。
      // 非小窗档 [_toggleMiniChrome] 自己早退，不需要在这里再判一次。
      toggleMiniChrome: () =>
          _runWhenImmersiveAllowsShortcuts(_toggleMiniChrome),
      // 'L' = 开/关字幕跳转列表（TODO-069）。
      toggleSubtitleList: () =>
          _runWhenImmersiveAllowsShortcuts(_toggleSubtitleJumpList),
      // BUG-1907：Ctrl+F = 开字幕列表并聚焦搜索框。
      searchSubtitleList: () =>
          _runWhenImmersiveAllowsShortcuts(_requestSubtitleListSearch),
      openSubtitleBrowser: () =>
          _runWhenImmersiveAllowsShortcuts(_toggleSubtitleBrowser),
      // Shift+L = 切换锁定 / 沉浸模式（TODO-101）。
      toggleImmersiveLock: _toggleImmersiveLock,
      // 'B' = 翻转字幕模糊（TODO-134：从内层独立 CallbackShortcuts 并入注册表）。
      toggleSubtitleBlur: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_toggleSubtitleBlur()),
      ),
      // TODO-840 Part B：Shift+B 循环遮蔽三态；H 开/关「隐藏主字幕」。
      cycleSubtitleObscure: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_cycleSubtitleObscure()),
      ),
      toggleSubtitleHide: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_toggleSubtitleHide()),
      ),
      // TODO-1382：Shift+G 循环副字幕遮蔽三态；Shift+H 开/关「隐藏副字幕」。
      cycleSecondarySubtitleObscure: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_cycleSecondarySubtitleObscure()),
      ),
      toggleSecondarySubtitleHide: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_toggleSecondarySubtitleHide()),
      ),
      toggleFavoriteSentence: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_toggleFavoriteCurrentCue()),
      ),
      replayCurrentSubtitle: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_replayCurrentCueAndKeepControls()),
      ),
      // 重播上一句（TODO-378，BUG-287，默认 Shift+R）：纯句子后退到上一条 cue 起点
      // 并起播。与「上一句字幕」(Ctrl+←) 的区别是起播与否——两者认定的上一句相同。
      replayPreviousSubtitle: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_replayPreviousCueAndKeepControls()),
      ),
      // 复制当前台词主 / 副（_Eb0txdN4H，默认空绑定）：不动播放、不唤控制条。
      copyCurrentSubtitle: () =>
          _runWhenImmersiveAllowsShortcuts(_copyCurrentSubtitle),
      copyCurrentSecondarySubtitle: () =>
          _runWhenImmersiveAllowsShortcuts(_copyCurrentSecondarySubtitle),
      // 循环当前句开关（Ix4j5SKUth，默认空绑定）：状态在画面右上角常驻标记上可见。
      toggleLoopCurrentSubtitle: () =>
          _runWhenImmersiveAllowsShortcuts(_toggleLoopCurrentCue),
      // 逐句学习工具（副屏 S6，默认 Ctrl+Shift+R / P / B）：状态归控制器，副屏视频面板
      // 走同一组方法；开关类动作以 OSD 反馈当前状态。
      replayCueThenPause: () =>
          _runWhenImmersiveAllowsShortcuts(_replayCurrentCueThenPause),
      toggleAutoPauseAtCueEnd: () =>
          _runWhenImmersiveAllowsShortcuts(_toggleAutoPauseAtCueEnd),
      toggleAbLoop: () => _runWhenImmersiveAllowsShortcuts(_toggleAbLoop),
      // 内封章节上/下一章（TODO-424，默认 PageUp/PageDown）：seek 到相邻章起点，
      // 无章节时 controller no-op。与跳句同范式（BUG-2030）：只续命、不唤起；章节**面板**
      // 里点条目仍 poke（那是指针交互，见 [_buildChapterList]）。直播频道没有章节，
      // 同一对键换上一台 / 下一台。
      previousChapter: sourceGated(
        ShortcutAction.videoPreviousChapter,
        () => _runWhenImmersiveAllowsShortcuts(() {
          _keepControlsAliveIfVisible();
          if (_liveChannel) {
            _stepEpisode(-1);
            return;
          }
          unawaited(
            _recordVideoJumpAround(
              controller.previousChapter,
              source: JumpSource.chapter,
            ),
          );
        }),
      ),
      nextChapter: sourceGated(
        ShortcutAction.videoNextChapter,
        () => _runWhenImmersiveAllowsShortcuts(() {
          _keepControlsAliveIfVisible();
          if (_liveChannel) {
            _stepEpisode(1);
            return;
          }
          unawaited(
            _recordVideoJumpAround(
              controller.nextChapter,
              source: JumpSource.chapter,
            ),
          );
        }),
      ),
      // 字幕对轴/匹配（用户请求）：Shift+A 一键弹波形对轴放大视图；z/x 整体平移字幕延迟
      // ±_kSubtitleDelayNudgeMs（走 _setDelayMs 写穿 delayMs 落盘 + OSD）。都过沉浸门控，
      // 与顶部快速设置面板同源、零第二套状态。TODO-2837：z/x 保持只调**主字幕轨**；
      // 副字幕独立调轴本轮只走快速设置面板（_setSecondaryDelayMs），不占新键位——
      // 加副轨微调快捷键前须查 docs/agent/shortcuts-inventory.md 撞键并走注册表新动作。
      openSubtitleAlign: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_openSubtitleWaveformAlign()),
      ),
      subtitleDelayIncrease: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_setDelayMs(_delayMs + _kSubtitleDelayNudgeMs)),
      ),
      subtitleDelayDecrease: () => _runWhenImmersiveAllowsShortcuts(
        () => unawaited(_setDelayMs(_delayMs - _kSubtitleDelayNudgeMs)),
      ),
      // asbplayer 式「字幕偏移对齐」（用户请求，默认 Ctrl+Shift+←/→）：把上一句 / 下一句
      // 字幕的起点整体平移到当前播放点。决策集中在纯函数 snapSubtitleDelayMs，写穿仍走
      // _setDelayMs（与 z/x 同一路径）。过沉浸门控，与 z/x 微调互补。
      alignSubtitleToPrev: () => _runWhenImmersiveAllowsShortcuts(
        () => _snapSubtitleDelayToCue(next: false),
      ),
      alignSubtitleToNext: () => _runWhenImmersiveAllowsShortcuts(
        () => _snapSubtitleDelayToCue(next: true),
      ),
      // videoEnterCaret：进入字级选词光标 / 已激活时对光标字符查词（双语义，
      // 沉浸查词门控在 _enterSubtitleCaret 内按 _immersiveAllowsLookup 判）。
      enterCaret: () => _handleEnterCaretAction(controller),
      // 统计 / 计时与控制条按钮同一入口；回看态不建 tracker，统计侧栏本就不进切换条。
      openStudyStatistics: () => _toggleVideoStatisticsPanel(),
      toggleStudyClock: _toggleVideoStudyClockManualPause,
      escape: _handleVideoEscapeAction,
    );
  }

  /// 「返回上一级」（[ShortcutAction.globalBack]，默认 Esc / Alt+← / 手柄 B）在视频页的
  /// 执行体：逐级退出阶梯。
  ///
  /// 抽成具名方法、不留在 [_buildVideoShortcutActions] 的闭包里，是因为它是整张表里
  /// **唯一一个不碰 [VideoPlayerController] 的动作**，而那张表只能用一个非空 controller
  /// 构造。加载态 / 资源缺失态（`_controller == null`）下两条输入通道要能单独调到它——
  /// 否则转圈时按 Esc / 手柄 B 根本不经本页解析，一路落到全局 universal 兜底，而
  /// [_buildLoadingBody] 专门留了「转圈时随时可退出」的返回入口，那条可达性在键盘和
  /// 手柄上就断了。
  ///
  /// 逐级退出：字幕跳转列表 / 剧集列表 / 侧栏 / 沉浸锁等前台层开着时先关一层，
  /// 不退页也不退全屏。层级表是 [_dismissTopForegroundLayer] 单点（BUG-1862 起与
  /// [PopScope]、系统返回键、手柄 B、屏幕返回按钮共用同一份），这里只保留「没有前台
  /// 层可关」之后的两级：全屏 → 退全屏；窗口 → 退页。
  ///
  /// 「退全屏」这一级**只**能留在这里、进不了 [_handleBackOrExit]：全屏是推到根
  /// navigator 的独立路由，全屏期间栈顶是它、本页 [PopScope] 根本轮不到（框架先 pop
  /// 全屏路由），把它并进汇聚点等于写一条永远不执行的分支。全屏期间经
  /// `Navigator.maybePop` 到达的返回由全屏路由里的 [VideoFullscreenBackScope] 接住，
  /// 走同一份 [_dismissTopForegroundLayer]（BUG-3423）。
  void _handleVideoEscapeAction() {
    if (_dismissTopForegroundLayer()) return;
    // 网页档的全屏是窗口全屏（无全屏路由），同一级「退全屏」。
    if (_driver.inWindowFullscreen) {
      unawaited(_driver.leaveWindowFullscreen());
      return;
    }
    final BuildContext? ctx = _videoControlsContext;
    if (ctx != null && ctx.mounted && isFullscreen(ctx)) {
      unawaited(_exitVideoFullscreen(ctx));
    } else {
      unawaited(_handleBackOrExit());
    }
  }

  /// TODO-1342：把一次手柄按键解析成视频动作并执行。桌面（GameInput/GameController
  /// 轮询）经外层 [Actions] 的 [GamepadButtonIntent] 派发到这里；Android/原生按键经
  /// [_handleVideoGamepadNativeKey] 走同一入口。仅解析 [ShortcutScope.video]
  /// 一个作用域——video 是独立界面，绝不与阅读器/主页的手柄导航冲突。命中
  /// 返回 true（消费该键、抑制 [GamepadService] 的 A=激活 / B=全局返回 / dpad=移焦
  /// 兜底）；未绑定返回 false，交回 [GamepadService] 的通用兜底（焦点移动等）。
  /// 执行体与键盘快捷键共用 [_buildVideoShortcutActions]，行为完全一致。
  bool _handleVideoGamepadButton(GamepadButton button) {
    // BUG-1453：Steam Input 等桌面映射可把一次手柄按键同时合成鼠标右键。先记录
    // 真实手柄边沿，让右键菜单入口把同源 secondary tap 去重；动作是否绑定不影响
    // 输入来源判定，故记录必须在注册表解析之前。
    _videoGamepadSecondaryTapDeduper.recordGamepadPress(
      _videoInputClock.elapsed,
    );
    final VideoPlayerController? controller = _controller;
    // 选词光标在弹窗面上时，方向/确认/退出等在注册表解析**之前**截获（阅读器
    // caret.part 同款 contextual 路由）；其余返回 false 走正常解析。字幕主面上的
    // 手柄查词归 ControllerLookupMode（它在页面派发之前消费自己的键）。
    if (_handleDiscMenuGamepad(button)) return true;
    if (_discOwnsInput) return true;
    if (_handleCaretGamepadButton(button)) return true;
    // 手柄重设计 P3：浮层面板打开时，D-pad/A 让位给通用焦点导航（面板内选行）——
    // 返回 false 交给 GamepadService 的 dpad=移焦 / A=激活兜底，而不是解析成
    // 音量 / seek / 播放暂停。焦点由 PanelFocusScope 在面板打开时领进面板；其余
    // 按钮照常解析（LB/RB seek 仍可用），B 经下方 universal 兜底走逐级退出关面板。
    if (_videoNavigablePanelOpen && isVideoPanelFocusNavButton(button)) {
      return false;
    }
    // 视频页分派计划（ShortcutSurface.video）：查词弹窗可见时弹窗覆盖层排最前
    // （dpad 上下 / X / Y 的词条导航 / 制卡 / 发音压过音量 / 上下条字幕，命中就在
    // 弹窗上执行完）；然后 video 专属键，未命中才落到「返回上一级」（universal，
    // 默认手柄 B）——B 的逐级退出（原 videoEscape）现在就走这条。B 不在
    // dictionaryPopup 绑定里，逐级退出关浮层的行为不变。
    final ({ShortcutAction action, bool ranOnPopup})? hit =
        resolveSurfaceGamepadButton(
          appModel.shortcutRegistry,
          ShortcutSurface.video,
          button,
        );
    if (hit == null) return false;
    if (hit.ranOnPopup) return true;
    final ShortcutAction action = hit.action;
    // BUG-924：词典浮层可见时，任一已绑手柄键先关顶层浮层并消费（对齐阅读器 + 键盘通道），
    // 而非穿透控制后台视频。放在解析出 action 之后——未绑定的键仍交回 GamepadService 兜底
    // （焦点移动等），不误吞导航。
    if (_hasVisiblePopup) {
      _dismissTopVisiblePopup();
      return true;
    }
    // 与键盘通道同款：「返回上一级」（手柄 B）的执行体不碰播放器，必须分流在
    // controller 门之前，否则加载态下手柄 B 退不出转圈中的视频页。
    if (action == ShortcutAction.globalBack) {
      _handleVideoEscapeAction();
      return true;
    }
    if (controller == null) return false;
    // BUG-3330：按住临时倍速走按住语义（与键盘同一状态机），松开沿见
    // [_handleVideoGamepadButtonRelease]。不进下面的翻转回调。
    if (action == ShortcutAction.videoHoldSpeed) {
      _handleHoldSpeedGamepadEdge(HoldSpeedEdge.press, button);
      return true;
    }
    final VoidCallback? callback = videoActionCallbacks(
      _buildVideoShortcutActions(controller),
    )[action];
    if (callback == null) return false;
    callback();
    return true;
  }

  /// 手柄按钮松开沿（BUG-3330）：桌面轮询经 [GamepadButtonReleaseIntent]、Android
  /// 经原生 [KeyUpEvent] 到这里。只有「按住」类动作关心松开，目前只有按住临时倍速。
  bool _handleVideoGamepadButtonRelease(GamepadButton button) =>
      _handleDiscMenuGamepadRelease(button) ||
      _handleHoldSpeedGamepadEdge(HoldSpeedEdge.release, button);

  /// 手柄的按住临时倍速：与键盘 [_handleHoldSpeedKey] 共用纯状态机
  /// [resolveHoldSpeedTransition]。按下沿只在调用方已解析出 videoHoldSpeed 时传入，
  /// 故按下沿恒视为命中绑定。返回是否消费。
  bool _handleHoldSpeedGamepadEdge(HoldSpeedEdge edge, GamepadButton button) {
    switch (resolveHoldSpeedTransition<GamepadButton>(
      edge: edge,
      trigger: button,
      activeTrigger: _holdSpeedGamepadButton,
      matchesHoldSpeedBinding: edge == HoldSpeedEdge.press,
    )) {
      case HoldSpeedKeyTransition.none:
        return false;
      case HoldSpeedKeyTransition.swallow:
        return true;
      case HoldSpeedKeyTransition.release:
        _holdSpeedGamepadButton = null;
        _releaseHoldSpeed();
        return true;
      case HoldSpeedKeyTransition.engage:
        _holdSpeedGamepadButton = button;
        _runWhenImmersiveAllowsShortcuts(_engageHoldSpeed);
        return true;
    }
  }

  /// TODO-1342：Android/原生手柄按键入口。控制器按键在移动端以 [KeyEvent] 到达，冒泡
  /// 到本页最外层的 [Focus]（[canRequestFocus] 为 false、不参与遍历、不夺焦，只旁观
  /// 冒泡）；仅当事件确实来自控制器类设备（[GamepadButton.fromKeyEvent] 非空）才接管，
  /// 其余键（普通键盘键、方向键光标编辑等）一律放行不消费，交回既有解析路径。
  KeyEventResult _handleVideoGamepadNativeKey(FocusNode node, KeyEvent event) {
    final GamepadButton? button = GamepadButton.fromKeyEvent(event);
    if (button == null) return KeyEventResult.ignored;
    final bool handled = switch (event) {
      KeyDownEvent() => _handleVideoGamepadButton(button),
      // BUG-3330：按住类动作要松开沿与重复沿（重复沿只在按住中被吞掉，其余放行）。
      KeyUpEvent() => _handleVideoGamepadButtonRelease(button),
      KeyRepeatEvent() => _handleHoldSpeedGamepadEdge(
        HoldSpeedEdge.repeat,
        button,
      ),
      _ => false,
    };
    return handled ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  /// 按住临时倍速的键盘入口（用户请求：与手机长按画面同语义——按下加速、松开
  /// 恢复）。按住语义需要 keyup 边沿，SingleActivator/CallbackShortcuts 表达不了，
  /// 故该动作的键盘绑定不进 activator 表（见 [buildVideoPlayerShortcutsFromRegistry]），
  /// 由本页最外层 [Focus] 的 onKeyEvent 直接判定：状态机是纯函数
  /// [resolveHoldSpeedKeyTransition]，绑定命中是 [keyDownMatchesHoldSpeed]（都在
  /// video_player_shortcuts.dart，可单测）。
  ///
  /// 与其它视频键语义对齐：词典浮层可见时先关浮层不执行（BUG-924 同款）；进入
  /// 动作过 [_runWhenImmersiveAllowsShortcuts] 沉浸锁门控；文本框持焦时不接管。
  /// keyup/repeat 只按触发键识别（不看修饰键/门控），保证任何情况下松开都能恢复。
  KeyEventResult _handleHoldSpeedKey(KeyEvent event) {
    final bool matches =
        event is KeyDownEvent &&
        _controller != null &&
        keyDownMatchesHoldSpeed(
          appModel.shortcutRegistry,
          event,
          hasEditableFocus: focusedEditableText() != null,
        );
    switch (resolveHoldSpeedKeyTransition(
      event: event,
      activeTriggerKey: _holdSpeedTriggerKey,
      matchesHoldSpeedBinding: matches,
    )) {
      case HoldSpeedKeyTransition.none:
        return KeyEventResult.ignored;
      case HoldSpeedKeyTransition.swallow:
        return KeyEventResult.handled;
      case HoldSpeedKeyTransition.release:
        _holdSpeedTriggerKey = null;
        _releaseHoldSpeed();
        return KeyEventResult.handled;
      case HoldSpeedKeyTransition.engage:
        // BUG-924 同语义：浮层可见时任何视频键先关顶层浮层、不执行原动作。
        if (_hasVisiblePopup) {
          _dismissTopVisiblePopup();
          return KeyEventResult.handled;
        }
        _holdSpeedTriggerKey = event.logicalKey;
        _runWhenImmersiveAllowsShortcuts(_engageHoldSpeed);
        return KeyEventResult.handled;
    }
  }

  /// 视频页的**鼠标绑定通道**（BUG-1995）：页面根 [Listener] 的 `onPointerDown` 入口。
  ///
  /// 与键盘 / 手柄两条通道同构：按下当场问注册表要动作（press-time 解析，不冻结表），
  /// 命中后走与它们完全相同的执行体。解析与按钮号折叠收在共享的
  /// [resolveMouseBindingAction] 里（全表面同一份判据，也与设置页的按键录制同一个
  /// 折叠函数）；左键在那里恒折不出按钮号，故永不可绑，正常点击 / 划词零影响。
  ///
  /// ⚠️ **本入口只在词典浮层不可见时可达**，所以这里**不写**任何「关浮层」逻辑。
  ///
  /// 浮层可见（或查词搜索中）时，[_buildPopupOverlay] 会在**根 Overlay**里挂一层
  /// `Positioned.fill` 的 [LookupDismissBarrier]。它虽然自称 translucent，内层却是
  /// `ColoredBox`——`_RenderColoredBox` 的命中行为是 **opaque**（颜色透明 ≠ 命中透明），
  /// 于是整个 barrier 子树 hitTest 返回 true，Overlay 的 Stack 就此停止向下测试，
  /// 事件根本到不了本页面。实测：barrier 显示时页面根 Listener 收到 0 个 pointerDown。
  /// 守卫见 `test/shortcuts/video_pointer_channel_reachability_test.dart`。
  ///
  /// 「浮层可见时按侧键关词典」由**另一条**路承担：浮层是原生 WebView，指针落在它上面
  /// 时由 [DictionaryPopupLayer] 自己的 Listener 折出 token 回传
  /// （[dictionaryPopupForwardedActions] → [onDictionaryPopupInputToken]）。那条路读的是
  /// `bindingsFor` / `resolve(surface, MouseShortcutInput)`，与本入口共用同一份绑定，
  /// 但不经过这里。
  void _handleVideoPointerDown(PointerDownEvent event) {
    if (_discLearningBlocked) return;
    final ShortcutAction? action = resolveMouseBindingAction(
      registry: appModel.shortcutRegistry,
      buttons: event.buttons,
      surface: ShortcutSurface.video,
    );
    if (action == null) return;
    dispatchClaimedMouseAction(
      event,
      () {
        // 「只关词典」在浮层不可见时按下 = 无事发生，这正是它存在的意义（给侧键一个
        // 没有副作用的落点）。返回 false = **不认领**，让 app 根兜底照常有机会解析同一
        // 个按钮上的 global 绑定（等价于键盘返回 ignored 让它冒泡）。
        if (action == ShortcutAction.videoDismissDict) return false;
        // BUG-2031：与键盘 / 手柄同款分流——「返回上一级」的执行体不碰播放器，必须排在
        // controller 门**之前**，否则加载态下侧键退不出转圈中的视频页。走的是本页的逐级
        // 退出 [_handleVideoEscapeAction]（先关面板 / 退全屏，最后才退页），与键盘 Esc、
        // 手柄 B 完全同一个执行体；此前阶梯里没有 universal，它只能落到 app 根那份平铺
        // 的 `maybePop()`，一按直接退整页，比键盘少了一级。
        if (action == ShortcutAction.globalBack) {
          _handleVideoEscapeAction();
          return true;
        }
        return _runVideoMouseAction(action);
      },
      onHeldRepeat: mouseBindingRepeatsWhileHeld(action)
          // 按住连发（逐帧 / seek / 音量……）：与键盘自动重复同一个执行体。
          ? () =>
                mounted && !_discLearningBlocked && _runVideoMouseAction(action)
          : null,
    );
  }

  /// 鼠标绑定的视频动作执行体（按下与按住连发共用）。返回本次是否真的执行了。
  bool _runVideoMouseAction(ShortcutAction action) {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return false;
    // 动作不在回调表里（例如 popupMineEntry 这类页面另行分流的）就不算本层派发过。
    final VoidCallback? run = videoActionCallbacks(
      _buildVideoShortcutActions(controller),
    )[action];
    if (run == null) return false;
    run();
    return true;
  }

  /// 视频页键盘通道的**唯一**派发点（方案 D）：每次按键当场问注册表，与手柄
  /// [_handleVideoGamepadButton] 逐段同构。
  ///
  /// 挂在 [_wrapVideoGamepadControls] 的 `Focus.onKeyEvent` 上——窗口 `build()` 与
  /// 全屏路由 `pageBuilder` 的唯一共同外层，也是**所有**子焦点节点（视频画面、
  /// media_kit 控制条、字幕列表、[PanelFocusScope] 圈起来的剧集轨 / 侧栏）的共同
  /// 祖先。BUG-1864 的根因就是「注册表声明的作用域是整页（[ShortcutScope.video]），
  /// 挂载点却只在 media_kit controls 子树」——面板是 `Video` 的**兄弟**，焦点一进
  /// 面板，整张表就够不着了。scope 与挂载点在这里第一次对齐。
  ///
  /// 判据全在纯函数 [resolveVideoKeyboardShortcut] 里（可单测）；本方法只负责取页面
  /// 态、按判决执行。执行体与手柄通道共用 [videoActionCallbacks]，所以两条通道命中
  /// 同一动作时行为逐字一致（含 [_runWhenImmersiveAllowsShortcuts] 沉浸锁门控）。
  bool _handleVideoKeyboardShortcut(KeyEvent event) {
    final VideoPlayerController? controller = _controller;
    final VideoKeyboardResolution resolution = resolveVideoKeyboardShortcut(
      appModel.shortcutRegistry,
      event,
      modifiers: currentKeyboardModifiers(HardwareKeyboard.instance),
      hasEditableFocus: focusedEditableText() != null,
      hasVisiblePopup: _hasVisiblePopup,
      // 「视频画面精确持焦」与 [_focusOwnership] 是同一个真相源（它 reclaim 的就是
      // 这个节点）：焦点落到控制条按钮或面板行上时 hasPrimaryFocus 自然为 false。
      videoSurfaceHoldsFocus: _videoFocusNode.hasPrimaryFocus,
      videoNavigablePanelOpen: _videoNavigablePanelOpen,
    );
    switch (resolution.dispatch) {
      case VideoKeyboardDispatch.ignore:
        return false;
      case VideoKeyboardDispatch.swallowRepeat:
        // 吃掉，什么都不做——见 VideoKeyboardDispatch.swallowRepeat 的文档。
        return true;
      case VideoKeyboardDispatch.popup:
        // 查词弹窗的四个动作（词条导航 / 制卡 / 发音）：执行体不在 videoActionCallbacks
        // 里，与手柄同一个弹窗执行体（BUG-5968）。
        runDictionaryPopupShortcut(resolution.action!);
        return true;
      case VideoKeyboardDispatch.dismissPopup:
        _dismissTopVisiblePopup();
        return true;
      case VideoKeyboardDispatch.run:
        final ShortcutAction action = resolution.action!;
        if (_discOwnsInput &&
            action != ShortcutAction.globalBack &&
            action != ShortcutAction.globalToggleFullscreen &&
            action != ShortcutAction.videoToggleFullscreen) {
          return true;
        }
        // 「返回上一级」的执行体是本页的逐级退出阶梯，整条不碰播放器
        // （[_handleVideoEscapeAction]），所以它必须分流在下面那道 controller 门**之前**：
        // 加载态 / 资源缺失态下 `_controller` 恒为 null，跟着整表一起被挡在门外就等于
        // 转圈时 Esc 不再走本页阶梯（[_buildLoadingBody] 的「随时可退出」在键盘上够不着）。
        if (action == ShortcutAction.globalBack) {
          _handleVideoEscapeAction();
          return true;
        }
        // BUG-2462：F11 只在**有 media_kit controls 子树**时才由本页接成「视频全屏」
        // （执行体拿 [_videoControlsContext] 推全屏路由）。加载态 / 失败态 / 缺资源态
        // 没有 controls，不消费、交回 app 根的窗口全屏——否则失败态里回调空转却返回
        // true，F11 变死键；加载态则与改前一致（先切窗口全屏，就绪后再按 F11 走
        // [_pushNeutralizedVideoFullscreen]，原生全屏已在、只补压路由）。
        if (action == ShortcutAction.globalToggleFullscreen) {
          final BuildContext? controlsContext = _videoControlsContext;
          if (controlsContext == null || !controlsContext.mounted) return false;
        }
        // 其余动作的执行体全部从 [_buildVideoShortcutActions] 取，而它要求一个非空
        // controller——播放器还没建好时那些动作本来也无事可做。不消费，交回既有路径。
        if (controller == null) return false;
        final Map<ShortcutAction, VoidCallback> callbacks =
            videoActionCallbacks(_buildVideoShortcutActions(controller));
        final VoidCallback? callback = callbacks[action];
        // 解析到了但本页没接线（universal scope 里 globalBack 之外的动作）：不消费，
        // 交回既有路径——与 [_handleVideoGamepadButton] 的 `callback == null` 同款。
        if (callback == null) return false;
        if (action == ShortcutAction.videoSeekForward &&
            event is KeyDownEvent &&
            _asbConfig.holdSeekForwardSpeed) {
          _beginSeekForwardTapHold(event.logicalKey);
          return true;
        }
        callback();
        return true;
    }
  }

  /// 快进键按下沿（已过主通道全部门控、解析为 videoSeekForward）：先不快进，等
  /// 松开或阈值到点再决定是短按还是长按（对齐 B 站：短按快进、按住临时倍速、松开
  /// 恢复，按住全程不跳进度）。
  void _beginSeekForwardTapHold(LogicalKeyboardKey key) {
    _seekHoldTimer?.cancel();
    _seekHoldKey = key;
    _seekHoldEngaged = false;
    _seekHoldTimer = Timer(kVideoSeekForwardHoldThreshold, () {
      _seekHoldTimer = null;
      if (!mounted || _seekHoldKey != key) return;
      // 松开沿丢了（窗口失焦等）就不进加速，免得倍速卡住没人恢复。
      if (!HardwareKeyboard.instance.isLogicalKeyPressed(key)) {
        _seekHoldKey = null;
        return;
      }
      if (_holdSpeedActive || _longPressPreviousSpeed != null) return;
      _runWhenImmersiveAllowsShortcuts(_engageHoldSpeed);
      _seekHoldEngaged = _holdSpeedActive;
    });
  }

  /// 快进键按下之后的重复 / 松开沿（判据见纯函数
  /// [resolveSeekForwardTapHoldFollowUp]）。必须排在主通道之前：主通道会把重复沿
  /// 解析成连发快进，松开沿则只有这里认。
  bool _handleSeekForwardTapHoldKey(KeyEvent event) {
    switch (resolveSeekForwardTapHoldFollowUp(
      event: event,
      pendingKey: _seekHoldKey,
      holdEngaged: _seekHoldEngaged,
    )) {
      case SeekForwardTapHoldTransition.none:
        return false;
      case SeekForwardTapHoldTransition.swallow:
        return true;
      case SeekForwardTapHoldTransition.tapSeek:
        _endSeekForwardTapHold();
        final VideoPlayerController? controller = _controller;
        if (controller != null) {
          videoActionCallbacks(
            _buildVideoShortcutActions(controller),
          )[ShortcutAction.videoSeekForward]?.call();
        }
        return true;
      case SeekForwardTapHoldTransition.releaseHold:
        _endSeekForwardTapHold();
        _releaseHoldSpeed();
        return true;
    }
  }

  void _endSeekForwardTapHold() {
    _seekHoldTimer?.cancel();
    _seekHoldTimer = null;
    _seekHoldKey = null;
    _seekHoldEngaged = false;
  }

  /// TODO-1342：把整页子树包进手柄输入层。外层 [Actions] 接桌面轮询派发的
  /// [GamepadButtonIntent]；内层 [Focus] 只旁观 Android 原生手柄按键的冒泡（不夺焦、
  /// 不参与焦点遍历，故不干扰 [_videoFocusNode] 的键盘持焦与既有 [autofocus] 时序）。
  Widget _wrapVideoGamepadControls(Widget child) {
    return Actions(
      actions: <Type, Action<Intent>>{
        GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
          onInvoke: (GamepadButtonIntent intent) =>
              _handleVideoGamepadButton(intent.button),
        ),
        // BUG-3330：桌面轮询的松开沿（按住临时倍速松手恢复）。
        GamepadButtonReleaseIntent: CallbackAction<GamepadButtonReleaseIntent>(
          onInvoke: (GamepadButtonReleaseIntent intent) =>
              _handleVideoGamepadButtonRelease(intent.button),
        ),
        // 手柄长按 A：选词光标在弹窗面上时等价阅读器「长按标记词典」；其余情况
        // 返回 false 交回 GamepadService 全局兜底（与阅读器同款接线）。
        GamepadLongPressIntent: CallbackAction<GamepadLongPressIntent>(
          onInvoke: (GamepadLongPressIntent intent) =>
              _handleCaretGamepadLongPress(intent.button),
        ),
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (FocusNode node, KeyEvent event) {
          if (_handleDiscMenuKey(event)) return KeyEventResult.handled;
          // videoEnterCaret：选词光标激活期，光标键（方向 / Enter / Esc / Tab /
          // [ ] / , .）先于注册表解析被截获——选词是模态操作，裸方向键在这时是移动
          // 光标而不是 seek / 调音量。带硬修饰的组合键（Ctrl+← 上一句等）不算光标键，
          // 由 [_handleCaretUnboundKey] 自己放行、落到下面的注册表解析。
          if (_handleCaretUnboundKey(event)) {
            return KeyEventResult.handled;
          }
          // BUG-880：Shift 按下瞬间在最后指针位置反查字幕字符立即查词，根治「光标停在词上
          // 不动、按 Shift 却不触发」（查词只在鼠标移动的 hover 事件上派发）。不消费按键，
          // Shift 组合键 / 其它快捷键行为不变。
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.shiftLeft ||
                  event.logicalKey == LogicalKeyboardKey.shiftRight)) {
            _triggerShiftLookupAtLastPointer();
          }
          // 按住临时倍速（按下加速/松开恢复）需要 keyup 边沿，activator 表达不了，
          // 故按下 / 松开都在这里按注册表绑定判定（见 _handleHoldSpeedKey）。必须排在
          // 主通道之前：主通道只看按下 / 重复沿，松开沿只有这里认。
          if (!_discLearningBlocked &&
              _handleHoldSpeedKey(event) == KeyEventResult.handled) {
            return KeyEventResult.handled;
          }
          // 快进键短按 / 长按：按下沿由主通道接管后，重复与松开沿在这里判。
          if (_handleSeekForwardTapHoldKey(event)) {
            return KeyEventResult.handled;
          }
          // 视频快捷键主通道（方案 D）：press-time 问注册表，整页唯一挂载点。
          if (_handleVideoKeyboardShortcut(event)) {
            return KeyEventResult.handled;
          }
          return _handleVideoGamepadNativeKey(node, event);
        },
        // BUG-880：页面根持续记录全局指针位置（不消费、不影响下层控制条 / 查词手势），供
        // Shift 按下时反查。浮层打开后 barrier 盖住这里收不到 hover，由 [_onDismissBarrierHover]
        // 接力更新同一字段。
        // 到这里的 hover 一定是用户的鼠标（BUG-2453 起页面不再合成任何指针事件，BUG-1798
        // 的按设备号过滤随之删除）。
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerHover: (PointerHoverEvent event) {
            _lastGlobalPointerPos = event.position;
          },
          // BUG-1995：视频页此前**没有**「PointerDownEvent → MouseBinding → 派发」
          // 这条链路（video scope 的 mouse 通道因此是关的，设置页连绑定入口都不给）。
          // reader 能用鼠标侧键关词典，靠的是它正文是 WebView、侧键走 DOM mousedown
          // 回传 Dart —— 视频页没有 WebView 正文，那条路复制不过来，只能把这条链路
          // 真的建出来。挂在已有的页面根 Listener 上，不新增层级。
          //
          // `Listener` 不进手势 arena、不消费点击，media_kit 控件 / 进度条 / 字幕
          // 查词的既有手势行为零变化。
          onPointerDown: _handleVideoPointerDown,
          child: child,
        ),
      ),
    );
  }

  /// media_kit 桌面控制主题。底部胶囊条改成居中传输组
  /// `[−Ns][上一句][暂停][下一句][+Ns]`（清空中央 primaryButtonBar 避免重复），
  /// 左端进度、右端全屏；顶栏右侧放 截图/字幕/音轨/倍速/设置 图标（参照截图）。
  /// 上/下一句走 cue 导航（无字幕/转场段对称回退/前进，
  /// [VideoPlayerController.skipToPrevCueOrSeekBack]/[VideoPlayerController.skipToNextCueOrSeekForward]）。

  /// TODO-399 decision 3b: every chip-renderable button (learning keys PLUS the
  /// transport / nav keys: play/pause, seek +/-, cue nav, screenshot, subtitle /
  /// audio track, episode list, fullscreen) that the user placed into [slot],
  /// in order. Non-chip special renders ([volume], [title],
  /// [positionIndicator]) stay on their dedicated render paths.
  List<VideoControlItem> _slotChipItems(VideoControlSlot slot) {
    return <VideoControlItem>[
      for (final VideoControlItem item in _controlLayout.itemsIn(slot))
        if (item.isChipRenderable &&
            item != VideoControlItem.volume &&
            _shouldRenderControlItem(item))
          item,
    ];
  }

  List<VideoBarEntry> _bottomSlotButtons(
    VideoControlSlot slot,
    VideoPlayerController controller, {
    required bool desktop,
    required VideoBarCluster cluster,
  }) {
    // **一次遍历**，按用户在槽内摆的真实顺序出控件。
    //
    // 旧写法是「先画完所有 chip，再把 volume 追加到槽尾」：`itemsIn(slot)` 里
    // volume 的真实下标被整个丢掉，用户在底栏槽内怎么拖音量都零视觉变化。默认
    // 布局出厂就已经分叉——bottomRight 是 `[volume, fullscreen, speed, …]`，
    // 编辑器按真实下标画、音量排**第一**，播放器却把它画在**最后**。
    //
    // 音量与其它按钮的差别只在**用哪个 widget 画**（它有浮层、要按槽位做几何避让），
    // 不在**画在第几位**。位置逻辑因此不该为它分叉：分派在循环体内做，顺序由
    // 唯一真相源 `itemsIn(slot)` 决定。
    //
    // volume 不经 [_shouldRenderControlItem]：与旧行为一致（旧写法问的是未经过滤
    // 的原始槽列表「在不在」），本次只改顺序、不改「画不画」。
    //
    // 时间指示器同理按它在 bottomLeft 里的真实下标出（旧写法恒插在左簇最前）；它是
    // 钉死项，永不收进「⋯」（BUG-2832）。
    return <VideoBarEntry>[
      for (final VideoControlItem item in _controlLayout.itemsIn(slot))
        // 时间指示器只在 bottomLeft 渲染（与旧行为一致）；别的槽里它既不是 chip 也不是
        // 音量，落到最后一个分支被 isChipRenderable 滤掉。
        if (item == VideoControlItem.positionIndicator &&
            slot == VideoControlSlot.bottomLeft)
          VideoBarEntry(
            cluster: cluster,
            child: _bottomPositionIndicator(desktop: desktop),
          )
        else if (item == VideoControlItem.volume)
          _videoBarEntry(
            item,
            controller,
            slot: slot,
            cluster: cluster,
            child: _buildVolumeButton(controller, desktop: desktop, slot: slot),
          )
        else if (item.isChipRenderable && _shouldRenderControlItem(item))
          _videoBarEntry(
            item,
            controller,
            slot: slot,
            cluster: cluster,
            child: _buildBottomSlotButton(
              item,
              controller,
              desktop: desktop,
              slot: slot,
            ),
            // ±Ns 放不下文字时先退成纯图标，再考虑收进「⋯」（BUG-2832：判据是
            // 这条栏**实际放不放得下**，不再是「底栏宽 >= 600」）。
            compactChild:
                item == VideoControlItem.seekBackward ||
                    item == VideoControlItem.seekForward
                ? _plainSlotButton(
                    item,
                    controller,
                    desktop: desktop,
                    slot: slot,
                  )
                : null,
          ),
    ];
  }

  /// 一个控件在 [VideoControlBar] 里的条目：收起优先级 / 成对组来自
  /// [videoControlItemBarPriority] / [videoControlItemBarHideGroup]，收进「⋯」后
  /// 菜单那一行与按钮本身走同一个执行体。
  VideoBarEntry _videoBarEntry(
    VideoControlItem item,
    VideoPlayerController controller, {
    required VideoControlSlot slot,
    required VideoBarCluster cluster,
    required Widget child,
    Widget? compactChild,
  }) {
    return VideoBarEntry(
      cluster: cluster,
      priority: videoControlItemBarPriority(item),
      group: videoControlItemBarHideGroup(item),
      menuAction: _videoBarMenuAction(item, controller, slot: slot),
      // 音量 / 倍速浮层锚在按钮的 CompositedTransformTarget 上；按钮一被收起就不再
      // 绘制，浮层（showWhenUnlinked: false）随之隐身，遮罩却还在吞下一次点击。
      // 锚点被收起时就把浮层关掉。
      onFolded: () {
        if (_activeControlPopoverSourceSlot == slot &&
            _activeControlPopoverSourceItem == item) {
          _hideControlPopover();
        }
      },
      compactChild: compactChild,
      child: child,
    );
  }

  /// 被收进「⋯」的控件在菜单里的那一行。音量的按钮是浮层锚点，菜单里没有可锚定的
  /// 按钮，所以菜单项就是「静音 / 取消静音」（与它的 tooltip 一致）；倍速传 null 锚点，
  /// [_showSpeedMenu] 会退回侧栏面板。其余一律交 [_activateVideoControlItem]。
  VideoBarMenuAction _videoBarMenuAction(
    VideoControlItem item,
    VideoPlayerController controller, {
    required VideoControlSlot slot,
  }) {
    if (item == VideoControlItem.volume) {
      return VideoBarMenuAction(
        icon: _volumeIconFor(_volumeDisplay.value),
        label: t.shortcut_action_video_toggle_mute,
        onSelected: () => unawaited(_toggleMute()),
      );
    }
    return VideoBarMenuAction(
      icon: _videoControlItemIcon(item),
      label: _videoControlItemTooltip(item),
      onSelected: () =>
          _activateVideoControlItem(item, controller, sourceSlot: slot),
    );
  }

  /// 「⋯」按钮：与同条栏其它按钮同款（media_kit 按钮、同图标尺寸），只在有控件被收起时
  /// 出现（[VideoControlBar] 决定）。
  Widget _videoBarMoreButton(
    VoidCallback open, {
    required bool desktop,
    bool tonal = false,
  }) {
    void onPressed() {
      // 与其它控制条按钮一致：按一下续命控制条，菜单弹出期间它不该在背后自己消失。
      _pokeControlsVisible();
      open();
    }

    return FushiTooltip(
      message: MaterialLocalizations.of(context).showMenuTooltip,
      child: _chromeIconButton(
        // MD3 Expressive：溢出菜单用竖排 ⋮（M3 顶栏 / 底栏的溢出惯例）。
        icon: _chromeSkin.overflowIcon,
        onPressed: onPressed,
        desktop: desktop,
        tonal: tonal,
      ),
    );
  }

  /// 「⋯」里只剩一项时画在「⋯」位置上的那枚按钮（[VideoControlBar.singleActionButtonBuilder]）：
  /// 与「⋯」同款同尺寸，图标 / tooltip 取那一项自己的，按下直接执行——只有一行的
  /// 菜单多点一下却什么也没省（工具栏规则：放得下就平铺）。
  Widget _videoBarSingleActionButton(
    VideoBarMenuAction action, {
    required bool desktop,
  }) {
    return FushiTooltip(
      message: action.label,
      child: _chromeIconButton(
        icon: action.icon,
        onPressed: () {
          _pokeControlsVisible();
          action.onSelected();
        },
        desktop: desktop,
      ),
    );
  }

  /// 「⋯」菜单开 / 关（[VideoControlBar.onMenuOpenChanged]）：开着期间按住控制条
  /// （[_controlsHeld] → fork `holdVisible`），菜单锚定的按钮不随自动隐藏消失。
  void _onVideoBarMenuOpenChanged(bool open) {
    if (!mounted) return;
    _controlsHoldMenuOpen = open;
    _syncControlsHold();
  }

  /// [_controlsHeld] 的唯一写入点：任一来源要求按住即按住。
  void _syncControlsHold() {
    _controlsHeld.value =
        _controlsHoldMenuOpen ||
        _controlsHoldJumpPanel ||
        _controlsHoldPopoverPress ||
        _episodeListVisible.value ||
        _topChromeHolds.isNotEmpty ||
        _controlsHoldSeekDrag;
  }

  /// MD3 Expressive 图标钮的直径：沿用旧 media_kit 按钮「字形 + 12」的命中区量级，
  /// 按钮行高（[_videoButtonBarHeight]）与字幕避让的几何不变。
  double get _m3eButtonExtent => 40 * _videoUiScale * _controlsDensityScale;

  /// 控制条上的一枚图标钮（顶栏 / 底栏 / 侧栏共用的唯一出口）。
  ///
  /// Apple：media_kit 的按钮壳 + SF 字形，与改动前逐像素相同。MD3：
  /// [VideoM3eIconButton]——24dp 级字形、圆形命中区、按下弹簧形变，[tonal] 时常驻
  /// tonal 圆底（顶栏按钮组）。两条分支都是同一位置上的单个叶子，焦点 / Tooltip /
  /// 语义链路一致。
  Widget _chromeIconButton({
    required IconData icon,
    required VoidCallback onPressed,
    required bool desktop,
    bool tonal = false,
    bool selected = false,
    VideoM3eButtonTone tone = VideoM3eButtonTone.neutral,
    double? appleIconSize,
  }) => _chromeSkin.iconButton(
    this,
    icon: icon,
    onPressed: onPressed,
    desktop: desktop,
    tonal: tonal,
    selected: selected,
    tone: tone,
    glyphSize: appleIconSize,
  );

  /// 状态型按钮的 tonal 强调档（M3E「中性面 + 关键处 tonal 色块」）：面板 / 列表
  /// 已打开、字幕已开 → secondary；当前句已收藏 → tertiary；其余中性。
  VideoM3eButtonTone _videoControlItemTone(VideoControlItem item) =>
      _chromeSkin.itemTone(this, item);

  /// [_videoControlItemTone] 的 M3E 判定（Apple 恒中性）。
  VideoM3eButtonTone _m3eControlItemTone(VideoControlItem item) {
    final _VideoSidePanelKind? panel = _videoSidePanel.value?.kind;
    bool on;
    switch (item) {
      case VideoControlItem.subtitleList:
        on = _subtitleListVisible.value;
      case VideoControlItem.episodeList:
        on = _episodeListVisible.value;
      case VideoControlItem.liveChat:
        on = _liveChatVisible.value;
      case VideoControlItem.chapterList:
        on = panel == _VideoSidePanelKind.chapters;
      case VideoControlItem.settings:
        on = panel == _VideoSidePanelKind.settings;
      case VideoControlItem.statistics:
        on = panel == _VideoSidePanelKind.statistics;
      // 计时键：手动暂停着 = secondary 选中态（「计时已停」是要一眼看到的状态）。
      case VideoControlItem.studyTimer:
        on = _studyClockManualPaused.value;
      case VideoControlItem.subtitleTrack
          when panel == _VideoSidePanelKind.subtitle:
        on = true;
      case VideoControlItem.audioTrack when panel == _VideoSidePanelKind.audio:
        on = true;
      // 弹幕开关：开着 = secondary tonal 选中态（M3E toggle），关 = 中性。
      case VideoControlItem.danmaku:
        on = appModel.prefsRepo.videoDanmakuEnabled;
      case VideoControlItem.subtitleTrack:
        {
          on = switch (SubtitleTrackRef.parse(_currentSubtitleSource)) {
            null || SubtitleTrackOff() => false,
            SubtitleTrackEmbedded() ||
            SubtitleTrackFile() ||
            SubtitleTrackHostSidecar() ||
            SubtitleTrackUnrecognized() => true,
          };
        }
      case VideoControlItem.favoriteSentence:
        {
          final AudioCue? cue = _controller?.currentCue;
          return cue != null && _isCueFavorited(cue)
              ? VideoM3eButtonTone.tertiary
              : VideoM3eButtonTone.neutral;
        }
      default:
        on = false;
    }
    return on ? VideoM3eButtonTone.secondary : VideoM3eButtonTone.neutral;
  }

  /// 驱动 [_videoControlItemTone] 的状态源（面板 / 列表开关）。字幕源与收藏随页面
  /// setState / 控制器通知重建。
  late final Listenable _videoChromeToneListenable =
      Listenable.merge(<Listenable>[
        _subtitleListVisible,
        _episodeListVisible,
        _liveChatVisible,
        _videoSidePanel,
        _studyClockManualPaused,
      ]);

  /// 倍速≠1.0 时倍速按钮换成显示数值的 secondary tonal 胶囊（M3E）。
  Widget _m3eSpeedValueButton({required VoidCallback onPressed}) {
    final ColorScheme chrome = videoM3eChromeScheme(
      Theme.of(context).colorScheme,
    );
    final double extent = _m3eButtonExtent;
    final String label = _playbackSpeed == _playbackSpeed.roundToDouble()
        ? '${_playbackSpeed.toStringAsFixed(1)}x'
        : '${_playbackSpeed.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '')}x';
    return FushiTooltip(
      message: _videoControlItemTooltip(VideoControlItem.speed),
      child: SizedBox(
        height: extent,
        child: Material(
          color: chrome.secondaryContainer,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: extent * 0.3),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: chrome.onSecondaryContainer,
                    fontSize:
                        Theme.of(context).textTheme.labelLarge!.fontSize! *
                        _videoUiScale *
                        _controlsDensityScale,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<AudioCue>? _m3eCueDensitySource;
  int _m3eCueDensityDurationMs = -1;
  List<double> _m3eCueDensityCache = const <double>[];

  /// MD3 进度条上的字幕密度刻度（[videoCueDensity]）：按主字幕 cue 表 + 时长缓存，
  /// 只在换字幕 / 时长变化时重算（进度条每次重建都会来问）。
  List<double> _m3eCueDensity(
    VideoPlayerController controller,
    Duration duration,
  ) {
    final List<AudioCue> cues = controller.cues;
    final int ms = duration.inMilliseconds;
    if (identical(cues, _m3eCueDensitySource) &&
        ms == _m3eCueDensityDurationMs) {
      return _m3eCueDensityCache;
    }
    _m3eCueDensitySource = cues;
    _m3eCueDensityDurationMs = ms;
    _m3eCueDensityCache = videoCueDensity(<({int startMs, int endMs})>[
      for (final AudioCue cue in cues) (startMs: cue.startMs, endMs: cue.endMs),
    ], ms);
    return _m3eCueDensityCache;
  }

  /// 槽位是否在顶栏（顶栏按钮在 MD3 下是 tonal 圆钮组）。
  bool _isTopSlot(VideoControlSlot slot) =>
      slot == VideoControlSlot.topLeft ||
      slot == VideoControlSlot.topCenter ||
      slot == VideoControlSlot.topRight;

  /// 标题项落在顶部哪个槽（用户可把它拖到 topLeft / topCenter / topRight）；没放置
  /// 或被移除时返回 null。标题是单实例项（[VideoControlItem.isSingleInstance]），
  /// `VideoControlLayout` 保证它最多出现在一个槽里。
  VideoControlSlot? _topBarTitleSlot() {
    for (final VideoControlSlot slot in const <VideoControlSlot>[
      VideoControlSlot.topLeft,
      VideoControlSlot.topCenter,
      VideoControlSlot.topRight,
    ]) {
      if (_controlLayout.itemsIn(slot).contains(VideoControlItem.title)) {
        return slot;
      }
    }
    return null;
  }

  /// 标题在顶栏里夹在哪两段按钮之间（喂给 [VideoTopBarSlots]）。
  VideoTopBarTitlePlacement _topBarTitlePlacement() {
    switch (_topBarTitleSlot()) {
      case VideoControlSlot.topLeft:
        return VideoTopBarTitlePlacement.left;
      case VideoControlSlot.topRight:
        return VideoTopBarTitlePlacement.right;
      default:
        return VideoTopBarTitlePlacement.center;
    }
  }

  Widget _topBarTitle() {
    final VideoControlSlot? slot = _topBarTitleSlot();
    if (slot == null) {
      // 标题项没配置：交回零宽占位，整条顶栏宽都归两侧按钮组。绝不能返回 Spacer
      // （= Expanded/FlexFit.tight）——那会让「空的中段」硬占一份顶栏宽，用户把标题
      // 关掉后中间明明是空白、右上角按钮却照旧被挤进滚动区裁掉（本轮修复的现象）。
      return const SizedBox.shrink();
    }
    // TODO-642 → 本轮：标题不再参与 Row 的 flex 分配（旧实现是 Flexible(loose)，与
    // 左右按钮组各占 flex:1 → Flex 把整宽**平分**成三份，loose 用不完的空间又不回流，
    // 所以右侧按钮组无论如何最多只拿 1/3 顶栏宽、多出来的按钮被裁进横滚区）。改由
    // [VideoTopBarSlots] 按「按钮按需优先、标题吃剩余」的固定优先级分宽：按钮永远完整
    // 可见，标题只在剩余宽里显示、靠 maxLines:1 + ellipsis 优雅截断。
    //
    // 标题被拖进按钮槽时也走这里（不再有 220 宽的内联块跟同组按钮抢位）：位置由
    // [_topBarTitlePlacement] 交给顶栏布局还原，对齐跟随所在槽——落在 topRight 就靠
    // 右贴住它后面那段按钮，其余靠左。
    //
    // 标题走 ValueListenableBuilder（BUG-120）：全屏路由不随页面 setState 重建，
    // 监听 _titleNotifier 才能在全屏换集后刷新标题。
    // 本方法只服务 M3E 顶栏（[_VideoChromeSkin.topButtonBar]）；Apple 顶栏标题见
    // [_appleTopBarTitleText]。
    return _m3eTopBarTitle(
      alignment: slot == VideoControlSlot.topRight
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
    );
  }

  /// Apple 顶栏标题（[_VideoAppleChrome._appleTopButtonBar]）。标题不在玻璃里：
  /// 控制条显隐时跟玻璃同一条进度淡（[FushiGlassPresenceFade]）。
  Widget _appleTopBarTitleText({required AlignmentGeometry alignment}) {
    return FushiGlassPresenceFade(
      child: Align(
        alignment: alignment,
        child: ValueListenableBuilder<String?>(
          valueListenable: _titleNotifier,
          builder: (BuildContext _, String? title, __) => Text(
            title ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: alignment == AlignmentDirectional.centerEnd
                ? TextAlign.end
                : alignment == AlignmentDirectional.center
                ? TextAlign.center
                : TextAlign.start,
            style: _videoControlTitleStyle(),
          ),
        ),
      ),
    );
  }

  /// MD3 Expressive 浮动标题区：两行——作品 / 集名（titleMedium 档，单行省略）+
  /// 合集里的集序（bodySmall 档，降一级透明度）。单集视频只有一行。
  ///
  /// 集序随 [_titleNotifier] 一起重建：换集时标题推送在前，全屏路由（主题快照）里
  /// 也能跟上（BUG-120 同一条路）。
  Widget _m3eTopBarTitle({required AlignmentGeometry alignment}) {
    final TextAlign textAlign = alignment == AlignmentDirectional.centerEnd
        ? TextAlign.end
        : alignment == AlignmentDirectional.center
        ? TextAlign.center
        : TextAlign.start;
    final CrossAxisAlignment cross = alignment == AlignmentDirectional.centerEnd
        ? CrossAxisAlignment.end
        : alignment == AlignmentDirectional.center
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final double scale = _videoUiScale * _controlsDensityScale;
    return Align(
      alignment: alignment,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 8 * scale),
        child: ValueListenableBuilder<String?>(
          valueListenable: _titleNotifier,
          builder: (BuildContext _, String? title, __) {
            final String? episode = _liveChannel
                ? _playlistTitle
                : _isPlaylist
                ? t.video_player_episode_of(
                    n: _currentEpisode + 1,
                    count: _episodes.length,
                  )
                : null;
            // M3E 浮动工具栏：标题是一枚独立的浮动胶囊（返回键胶囊与右侧按钮组
            // 胶囊之间），不再是压在画面上的带阴影白字。
            if ((title ?? '').isEmpty &&
                episode == null &&
                _m3eMergedBackButton() == null) {
              return const SizedBox.shrink();
            }
            final Widget? back = _m3eMergedBackButton();
            final Widget text = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: cross,
              children: <Widget>[
                Text(
                  title ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: textAlign,
                  style: _m3eTopBarTitleStyle(),
                ),
                if (episode != null)
                  Text(
                    episode,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: textAlign,
                    style: TextStyle(
                      color: videoM3eChromeForegroundOf(
                        context,
                      ).withValues(alpha: 0.7),
                      fontSize: 12 * scale,
                      height: 1.3,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 0.4,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
              ],
            );
            // 返回 + 标题合成一颗胶囊（高 48：40 的返回键 + 上下各 4）。
            return VideoM3eFloatingSurface(
              enabled: true,
              padding: back == null
                  ? EdgeInsets.symmetric(
                      horizontal: 16 * scale,
                      vertical: 6 * scale,
                    )
                  : EdgeInsets.fromLTRB(
                      4 * scale,
                      4 * scale,
                      16 * scale,
                      4 * scale,
                    ),
              child: back == null
                  ? text
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        back,
                        SizedBox(width: 4 * scale),
                        Flexible(child: text),
                      ],
                    ),
            );
          },
        ),
      ),
    );
  }

  /// MD3 Expressive 浮动标题胶囊里的作品名字样（播放顶栏与原盘菜单顶栏共用）。
  TextStyle _m3eTopBarTitleStyle() => TextStyle(
    color: videoM3eChromeForegroundOf(context),
    fontSize: 16 * _videoUiScale * _controlsDensityScale,
    height: 1.25,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.1,
  );

  /// M3E 顶栏：返回键是否并进标题胶囊——标题在中段（topCenter）、左上组只有返回键时
  /// 合成一颗「返回 + 标题」胶囊（遮挡最小化，2026-10-06）。用户把别的按钮放进左上、
  /// 或把标题挪走时照旧各自成胶囊。
  bool _m3eBackMergedIntoTitle(VideoControlLayout layout) {
    if (!_controlsDensity.showTopBar) return false;
    if (_topBarTitleSlot() != VideoControlSlot.topCenter) return false;
    final List<VideoControlItem> left = layout.itemsIn(
      VideoControlSlot.topLeft,
    );
    return left.length == 1 &&
        left.single == VideoControlItem.back &&
        _shouldRenderControlItem(VideoControlItem.back);
  }

  /// 并进标题胶囊的返回键（与左上组里的返回键同一执行体）；不合并时为 null。
  Widget? _m3eMergedBackButton() {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !_m3eBackMergedIntoTitle(_controlLayout)) {
      return null;
    }
    return FushiTooltip(
      message: _videoControlItemTooltip(VideoControlItem.back),
      child: _chromeIconButton(
        icon: _videoControlItemIcon(VideoControlItem.back),
        desktop: _isDesktopVideoControls,
        onPressed: () => _activateVideoControlItem(
          VideoControlItem.back,
          controller,
          sourceSlot: VideoControlSlot.topLeft,
        ),
      ),
    );
  }

  Widget _buildBottomSlotButton(
    VideoControlItem item,
    VideoPlayerController controller, {
    required bool desktop,
    required VideoControlSlot slot,
  }) {
    final VideoControlButton? legacy = item.legacyButton;
    if (legacy != null) {
      return _buildVideoControlButton(
        controller,
        legacy,
        desktop: desktop,
        slot: slot,
      );
    }
    switch (item) {
      case VideoControlItem.playPause:
        return FushiTooltip(
          message: t.video_bottom_play_pause,
          child: _chromeSkin.playPauseButton(
            this,
            controller,
            desktop: desktop,
            slot: slot,
          ),
        );
      case VideoControlItem.previousCue:
        return FushiTooltip(
          message: t.video_bottom_prev_cue,
          child: _chromeIconButton(
            icon: _chromeSkin.previousCueIcon,
            desktop: desktop,
            onPressed: () => _skipCueAndPokeControls(forward: false),
          ),
        );
      case VideoControlItem.nextCue:
        return FushiTooltip(
          message: t.video_bottom_next_cue,
          child: _chromeIconButton(
            icon: _chromeSkin.nextCueIcon,
            desktop: desktop,
            onPressed: () => _skipCueAndPokeControls(forward: true),
          ),
        );
      // 短 / 长步进：原样形态带 ±Ns 文字，秒数取 asbplayer 配置（短 seekSeconds、长
      // longSeekSeconds，动态）；放不下时的纯图标形态由 [_bottomSlotButtons] 作为
      // compactChild 另给，取哪个由 [VideoControlBar] 按实际宽度定（BUG-2832）。
      case VideoControlItem.seekBackward:
      case VideoControlItem.seekForward:
      case VideoControlItem.longSeekBackward:
      case VideoControlItem.longSeekForward:
        final bool forward =
            item == VideoControlItem.seekForward ||
            item == VideoControlItem.longSeekForward;
        final bool long =
            item == VideoControlItem.longSeekBackward ||
            item == VideoControlItem.longSeekForward;
        final num seconds = long
            ? _asbConfig.longSeekSeconds
            : _asbConfig.seekSeconds;
        final int stepMs = long ? _asbLongSeekMs : _asbSeekMs;
        return _seekLabelButton(
          icon: forward
              ? Icons.fast_forward_rounded
              : Icons.fast_rewind_rounded,
          label: forward
              ? t.video_bottom_seek_forward_seconds_label(seconds: seconds)
              : t.video_bottom_seek_back_seconds_label(seconds: seconds),
          tooltip: _videoControlItemTooltip(item),
          forward: forward,
          seconds: seconds,
          color: _videoChromeButtonForeground(Theme.of(context).colorScheme),
          onPressed: () => _seekRelative(forward ? stepMs : -stepMs),
        );
      case VideoControlItem.frameBackward:
        return _frameStepButton(controller, forward: false);
      case VideoControlItem.frameForward:
        return _frameStepButton(controller, forward: true);
      case VideoControlItem.fullscreen:
        // 移动端是转屏按钮（普通图标按钮，图标 / tooltip 随屏幕横竖变）。
        if (isMobilePlatform) {
          return _plainSlotButton(
            item,
            controller,
            desktop: desktop,
            slot: slot,
          );
        }
        return _buildFullscreenButton(desktop: desktop);
      case VideoControlItem.replayCue:
      case VideoControlItem.back:
      case VideoControlItem.immersiveLock:
      case VideoControlItem.screenshot:
      case VideoControlItem.clipExport:
      case VideoControlItem.subtitleTrack:
      case VideoControlItem.audioTrack:
      case VideoControlItem.previousEpisode:
      case VideoControlItem.nextEpisode:
      case VideoControlItem.episodeList:
      case VideoControlItem.previousChapter:
      case VideoControlItem.nextChapter:
      case VideoControlItem.chapterList:
      case VideoControlItem.liveChat:
      case VideoControlItem.danmaku:
      case VideoControlItem.ocrFrame:
      case VideoControlItem.statistics:
      case VideoControlItem.studyTimer:
      // 自定义「快捷键」按钮就是一个普通图标按钮：图标 / tooltip 由绑定动作决定
      // （见 `_videoControlItemIcon` / `_videoControlItemTooltip`），点击走
      // `_activateVideoControlItem` 查动作表。没有任何专属渲染需求。
      case VideoControlItem.customAction1:
      case VideoControlItem.customAction2:
      case VideoControlItem.customAction3:
      case VideoControlItem.customAction4:
        return _plainSlotButton(item, controller, desktop: desktop, slot: slot);
      case VideoControlItem.volume:
      case VideoControlItem.title:
      case VideoControlItem.positionIndicator:
      case VideoControlItem.speed:
      case VideoControlItem.subtitleList:
      case VideoControlItem.favoriteSentence:
      case VideoControlItem.settings:
        return const SizedBox.shrink();
    }
  }

  /// Apple：播放 / 暂停换成 SF 的 play.fill / pause.fill 实心字形（AVKit 不做
  /// Material 那种 play↔pause 形变动画），按钮是库的玻璃按钮
  /// （[VideoAppleBarButton]）；状态随 [controller] 重建。
  /// 移动端与 MD3 分支一样在按下时续命控制条（TODO-1059）。
  Widget _applePlayPauseButton(
    VideoPlayerController controller, {
    required bool desktop,
  }) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        // 与 MD3 播放键同一个尺寸源（[_videoPlayPauseIconSize]）。
        final double size = _videoPlayPauseIconSize;
        final Widget icon = FushiIcon(
          controller.isPlaying
              ? CupertinoIcons.pause_fill
              : CupertinoIcons.play_fill,
          size: size,
        );
        void onPressed() {
          _pokeControlsVisible();
          unawaited(controller.playOrPause());
        }

        return VideoAppleBarButton(
          onPressed: onPressed,
          extent: _appleButtonExtent(size, desktop: desktop),
          child: icon,
        );
      },
    );
  }

  /// MD3 Expressive 底栏播放键：主色实心的统一主播放键多边形（12 瓣饼干，
  /// 播放态转半瓣）；底栏槽位仍按 M3E 宽按钮占 1.3 倍高的宽度。点击路径与 Apple 分支相同（续命控制条 +
  /// `controller.playOrPause`）；按 [controller] 重建以跟随播放态。
  Widget _m3ePlayPauseButton(
    VideoPlayerController controller, {
    required VideoControlSlot slot,
  }) {
    final double extent = _m3eButtonExtent;
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) => VideoM3ePlayPauseButton(
        playing: controller.isPlaying,
        extent: extent,
        width: _isTopSlot(slot) ? extent : extent * 1.3,
        semanticLabel: t.video_bottom_play_pause,
        onPressed: () {
          _pokeControlsVisible();
          unawaited(controller.playOrPause());
        },
      ),
    );
  }

  Widget _plainSlotButton(
    VideoControlItem item,
    VideoPlayerController controller, {
    required bool desktop,
    required VideoControlSlot slot,
  }) {
    return FushiTooltip(
      message: _videoControlItemTooltip(item),
      child: ListenableBuilder(
        listenable: _videoChromeToneListenable,
        builder: (BuildContext _, Widget? __) => _chromeIconButton(
          icon: _videoControlItemIcon(item),
          desktop: desktop,
          // MD3 Expressive：上 / 下一集与底栏播放键连成一组（tonal 圆钮夹着主色宽
          // 播放键，[_m3ePlayPauseButton]）；其余按钮的底色由所在浮动胶囊提供。
          tonal:
              item == VideoControlItem.previousEpisode ||
              item == VideoControlItem.nextEpisode,
          tone: _videoControlItemTone(item),
          onPressed: () =>
              _activateVideoControlItem(item, controller, sourceSlot: slot),
        ),
      ),
    );
  }

  bool _shouldRenderControlItem(VideoControlItem item) {
    // 自定义「快捷键」按钮：**已绑的照常显示，未绑的只露一个加号**（用户拍板改口，
    // 此前是 4 个空槽全摆——一排一模一样的图标既占地方又看不出差别）。
    //
    // 空槽仍不是死按钮：露出来的那个加号点一下就地弹动作选择器（见
    // `_activateVideoControlItem`），这是手机上最短的配置路径——看得见 → 点得到 →
    // 当场配好，不用先翻进设置面板找编辑器；配完下一个空槽自动接上加号的位置。
    //
    // 想让快捷键按钮**彻底**消失（连加号都不要），走控件编辑器把槽位拖进隐藏托盘
    // （和其它按钮同一套操作）。编辑器不经本门控（它读 `layout.itemsIn`），所以 4 个
    // 槽位在那里永远都在、随时可配，不会因为播放器上只画一个而变得不可达。
    //
    // 已知边界：单独把「加号所在的那个槽位」拖进隐藏托盘（比如只藏快捷键1、留着
    // 2/3/4 都不绑），播放器上就一个加号也不剩——加号取的是绑定表里序号最小的空位，
    // 不去问它在哪个 slot。这是有意的：判据一旦掺进布局，就得回答「藏了 1 该由 2 顶上
    // 吗、2 也藏了呢」这类没有正确答案的问题。隐藏是用户自己的操作，托盘里随时拖回来。
    //
    // 本分支的形状被 video_custom_action_bindings_test 的源码守卫钉死（退回无条件
    // 显示全部槽位会变红），改这里请连它一起改。
    final int? customSlot = item.customActionSlotIndex;
    if (customSlot != null) {
      return _customActionBindings.actionAt(customSlot) != null ||
          customSlot == _customActionBindings.firstUnboundSlotIndex;
    }
    // 网页档（站点视频）：逐帧 / 截图 / 片段导出 / 音轨都要 libmpv 或本地媒体，按钮不画。
    if (!_driver.supportsControlItem(item)) {
      return false;
    }
    switch (item) {
      case VideoControlItem.previousEpisode:
      case VideoControlItem.nextEpisode:
      case VideoControlItem.episodeList:
        return _isPlaylist;
      case VideoControlItem.previousChapter:
      case VideoControlItem.nextChapter:
      case VideoControlItem.chapterList:
        return _hasChapters;
      // 聊天回放：只有探测到聊天回放的 YouTube 直播回放才有（见 live_chat.part.dart）。
      case VideoControlItem.liveChat:
        return _hasLiveChat;
      // 弹幕来源是本地文件（sidecar / Dandanplay 按文件 hash 匹配），或能向 host
      // 取文件指纹的互联远端流（BUG-3614，见 `_loadDanmakuForVideo`）；其余远端流
      // 没有弹幕来源，与章节 / 选集一样直接不渲染，免得放一个按了也不会有弹幕的开关。
      case VideoControlItem.danmaku:
        return _hasDanmakuSource;
      // 观看统计 / 计时开关：只在计观看统计时有意义（回看态 / 原盘菜单不建 tracker，
      // 见 [_ensureWatchTracker]）。
      case VideoControlItem.statistics:
      case VideoControlItem.studyTimer:
        return _watchTracker != null;
      case VideoControlItem.volume:
      case VideoControlItem.title:
      case VideoControlItem.positionIndicator:
        return false;
      // 逐帧后退 / 前进：libmpv frame-step / frame-back-step 只在桌面可用（移动端
      // media_kit 后端不支持，点了无反应）。仅桌面控制条渲染，避免移动端出现死按钮。
      case VideoControlItem.frameBackward:
      case VideoControlItem.frameForward:
        return _isDesktopVideoControls;
      // BUG-221：移动端不提供全屏（[_buildFullscreenButton] 同一判据）。在这道门上
      // 就排除，而不是画成零宽占位——零宽条目照样会被 [VideoControlBar] 当作可收起项
      // 收进「⋯」，菜单里冒出一行点了无效的「全屏」（BUG-2832 审查）。
      // BUG-221：移动端不进全屏路由。拍板台 P9AS-fvjJh 起移动端这个槽位是「转竖屏 /
      // 转横屏」按钮（[_toggleVideoScreenOrientation]，只改方向锁、不进全屏路由），
      // 两端都渲染。
      case VideoControlItem.fullscreen:
        return true;
      case VideoControlItem.back:
      case VideoControlItem.immersiveLock:
      case VideoControlItem.speed:
      case VideoControlItem.subtitleList:
      case VideoControlItem.favoriteSentence:
      case VideoControlItem.settings:
      case VideoControlItem.playPause:
      case VideoControlItem.seekBackward:
      case VideoControlItem.seekForward:
      case VideoControlItem.longSeekBackward:
      case VideoControlItem.longSeekForward:
      case VideoControlItem.previousCue:
      case VideoControlItem.nextCue:
      case VideoControlItem.replayCue:
      case VideoControlItem.screenshot:
      case VideoControlItem.ocrFrame:
      case VideoControlItem.clipExport:
      case VideoControlItem.subtitleTrack:
      case VideoControlItem.audioTrack:
        return true;
      case VideoControlItem.customAction1:
      case VideoControlItem.customAction2:
      case VideoControlItem.customAction3:
      case VideoControlItem.customAction4:
        // 不可达：函数开头对 isCustomAction 无条件返回 true。保留分支维持穷举检查。
        return false;
    }
  }

  /// TODO-421 phase 1: render the buttons the user placed into the **top** slots
  /// ([VideoControlSlot.topLeft] / [topRight]) as media_kit chrome buttons so
  /// they live INSIDE the fixed top bar row (`topButtonBar`), not in a separate
  /// floating strip below it. The user picked "Top bar (left/right)" expecting
  /// the real top bar, so the buttons are injected into the same [topButtonBar]
  /// array as the back / title / track-track chrome — they inherit the theme's
  /// `buttonBarButtonColor` / `buttonBarButtonSize` and fade in / out with the
  /// rest of the controls (a plain Fushi [IconButton] would not).
  ///
  /// Renders **every** chip-renderable item in the slot ([_slotChipItems]), not
  /// just the five learning keys: the customization editor's palette
  /// ([VideoControlItem.customizableItems]) lets users drop transport / nav keys
  /// (screenshot, audio track, seek, …) into the top slots too, so filtering to
  /// learning keys here would silently drop those placements off the player after
  /// the floating top rail is removed. The shared [_activateVideoControlItem]
  /// dispatcher handles both learning and transport / nav activation.
  ///
  /// The whole slot is one flex child of the fixed top bar. In particular,
  /// [VideoControlSlot.topRight] must stay a single right-aligned button group:
  /// if every button is injected as its own [Flexible] child of the outer row,
  /// Flutter spreads the right-side buttons toward the title/middle on narrow
  /// windows. When squeezed, the group collapses its lowest-priority buttons into
  /// a trailing "⋯" menu ([VideoControlBar], BUG-2832) instead of scrolling /
  /// clipping them, so every visible button stays whole and full size.
  ///
  /// 右上组挂「⋯」的那一段（[_isLastTopRightSegment]）同时挂「跳转记录」：段头一枚
  /// 独立的「↶ / ↷」按钮胶囊（[_videoJumpHistoryTopBarGroup]），「⋯」里有历史时多
  /// 一行「跳转记录」。两者随历史 / 自动隐藏 / 小窗 / 沉浸锁变化，全屏路由不随页面
  /// setState 重建，所以这一段包一层 [ListenableBuilder]。
  Widget _topBarSlotGroup(
    VideoControlSlot slot,
    VideoPlayerController controller, {
    required VideoControlLayout layout,
    required bool desktop,
    required VideoTopBarSegment segment,
    BuildContext? jumpContext,
  }) {
    // 挂「⋯」的那一段：先包一层 [ListenableBuilder]，在它里面带着 jumpContext 再进
    // 本方法一次（同一份按钮组构建，不另抄一份）。
    final bool jumpSegment = _isLastTopRightSegment(slot, layout, segment);
    if (jumpSegment && jumpContext == null) {
      return ListenableBuilder(
        listenable: _videoJumpToolbarListenable,
        builder: (BuildContext jumpContext, Widget? _) {
          final Widget group = _topBarSlotGroup(
            slot,
            controller,
            layout: layout,
            desktop: desktop,
            segment: segment,
            jumpContext: jumpContext,
          );
          final Widget? webHosting = _driver.hostingTopBarButton(
            desktop: desktop,
          );
          if (!_videoJumpToolbarShown && webHosting == null) return group;
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (webHosting != null) webHosting,
              if (_videoJumpToolbarShown)
                _videoJumpHistoryTopBarGroup(jumpContext, desktop: desktop),
              Flexible(child: group),
            ],
          );
        },
      );
    }
    final VideoBarEntry? jumpMenu = jumpContext == null
        ? null
        : _videoJumpHistoryMenuEntry(jumpContext);
    final List<VideoControlItem> rawItems = layout.itemsIn(slot);
    // 标题项被拖进按钮槽时，它在槽内的索引位置有语义（`VideoControlLayout` 保序），
    // 所以按标题把该槽切成 lead / tail 两段按钮，标题本身由顶栏的 title 槽渲染、
    // **最后**才分宽（[VideoTopBarSlots]）。此前标题是组内一个 220 宽的内联块，会跟
    // 同组按钮抢横向空间、把按钮挤进横滚区——那正是「名称挡住按钮」的另一半根因。
    final int titleIndex = rawItems.indexOf(VideoControlItem.title);
    final List<VideoControlItem> scoped;
    if (titleIndex < 0) {
      scoped = segment == VideoTopBarSegment.lead
          ? rawItems
          : const <VideoControlItem>[];
    } else {
      scoped = segment == VideoTopBarSegment.lead
          ? rawItems.sublist(0, titleIndex)
          : rawItems.sublist(titleIndex + 1);
    }
    final List<VideoControlItem> items = <VideoControlItem>[
      for (final VideoControlItem item in scoped)
        if (item.isChipRenderable &&
            _shouldRenderControlItem(item) &&
            // M3E：返回键并进标题胶囊（[_m3eBackMergedIntoTitle]），不再单独成胶囊。
            !(item == VideoControlItem.back &&
                slot == VideoControlSlot.topLeft &&
                _m3eBackMergedIntoTitle(layout)))
          item,
    ];
    // 右上按钮组的最后一段挂「⋯」：移出播放器、又不属于右下传输 / 学习组的动作
    // （音轨、片段导出、上下集、上下章……）常驻这里。
    final bool lastTopRightSegment = _isLastTopRightSegment(
      slot,
      layout,
      segment,
    );
    final List<VideoBarEntry> folded = lastTopRightSegment
        ? <VideoBarEntry>[
            ..._foldedBarEntries(
              layout,
              controller,
              slot: slot,
              include: (VideoControlItem item) =>
                  !_kVideoBottomFoldedItems.contains(item),
            ),
            if (jumpMenu != null) jumpMenu,
            ?_videoWorkComboMenuEntry(),
          ]
        : const <VideoBarEntry>[];
    // 原盘会话播放正片时，「主菜单 / 弹出菜单」挂在右上组头部：与其它顶栏按钮同一
    // 显隐（随控制条淡出）、同一外观，窄屏同样收进「⋯」。
    final List<VideoBarEntry> disc =
        lastTopRightSegment && controller.isBlurayNavigationSession
        ? _discNavigationBarEntries(desktop: desktop)
        : const <VideoBarEntry>[];
    if (items.isEmpty && folded.isEmpty && disc.isEmpty) {
      return const SizedBox.shrink();
    }

    Widget buttonFor(VideoControlItem item) {
      final LayerLink? popoverLink = item == VideoControlItem.speed
          ? _controlPopoverLinkFor(slot, item)
          : null;
      final Widget button = FushiTooltip(
        message: _videoControlItemTooltip(item),
        child: ListenableBuilder(
          listenable: _videoChromeToneListenable,
          builder: (BuildContext _, Widget? __) => _chromeIconButton(
            icon: _videoControlItemIcon(item),
            desktop: desktop,
            // M3E：按钮组整体是一枚浮动胶囊；当前打开的面板对应的按钮亮
            // secondary 选中色块，其余中性。
            tone: _videoControlItemTone(item),
            onPressed: () => _activateVideoControlItem(
              item,
              controller,
              popoverLink: popoverLink,
              sourceSlot: slot,
            ),
          ),
        ),
      );
      if (popoverLink == null) return button;
      return _controlPopoverAnchor(
        kind: _VideoControlPopoverKind.speed,
        link: popoverLink,
        desktop: desktop,
        sourceSlot: slot,
        sourceItem: VideoControlItem.speed,
        child: button,
      );
    }

    // 按钮组按**实际显示的内容宽**收缩（fill: false），[VideoTopBarSlots] 才能先把两侧
    // 按钮要的宽度足额给出去、把真正剩下的宽度交给标题。放不下时不再横滚裁切（旧
    // reverse 横向列表把右组从左边裁掉，「剧集列表」只露出半个图标——截图里返回键
    // 后面那个小「▸」，BUG-2832），而是按优先级收进组尾的「⋯」，按钮永远完整。
    //
    // Apple：整组按钮垫一块透明液态玻璃（iOS 26 顶栏：返回是一枚玻璃圆钮，右上角
    // 动作收进一枚玻璃胶囊）。玻璃是按钮组背后的兄弟层，MD3 下是空盒、零内边距，
    // 按钮组本身的位置 / 约束 / 焦点链路不变。
    Widget buttonGroup() {
      return VideoControlBar(
        fill: false,
        clusterStyle: _m3eFloatingBarStyle(verticalAlignment: 0),
        moreButtonBuilder: (VoidCallback open) =>
            _videoBarMoreButton(open, desktop: desktop),
        singleActionButtonBuilder: (VideoBarMenuAction action) =>
            _videoBarSingleActionButton(action, desktop: desktop),
        onMenuOpenChanged: _onVideoBarMenuOpenChanged,
        entries: <VideoBarEntry>[
          ...disc,
          for (final VideoControlItem item in items)
            _videoBarEntry(
              item,
              controller,
              slot: slot,
              cluster: VideoBarCluster.start,
              child: buttonFor(item),
            ),
          ...folded,
        ],
      );
    }

    // 本方法只服务 M3E 顶栏（[_VideoChromeSkin.topButtonBar]）：按钮组外形由
    // [VideoBarClusterStyle] 胶囊给，背后没有玻璃。
    return buttonGroup();
  }

  /// [slot] / [segment] 是不是右上组挂「⋯」的最后一段（槽里没有标题时是 lead，有
  /// 标题时是标题之后的 tail）。
  bool _isLastTopRightSegment(
    VideoControlSlot slot,
    VideoControlLayout layout,
    VideoTopBarSegment segment,
  ) {
    if (slot != VideoControlSlot.topRight) return false;
    final bool hasTitle = layout.itemsIn(slot).contains(VideoControlItem.title);
    return hasTitle
        ? segment == VideoTopBarSegment.tail
        : segment == VideoTopBarSegment.lead;
  }

  String get _clipExportTooltip {
    if (_clipExporting) return t.video_clip_exporting;
    if (_clipExportMarking) return t.video_clip_export_stop;
    return t.video_clip_export_start;
  }

  IconData get _clipExportIcon {
    if (_clipExporting) return Icons.hourglass_top;
    if (_clipExportMarking) return Icons.stop_circle_outlined;
    return Icons.movie_creation_outlined;
  }

  /// Icon for any chip-renderable [VideoControlItem] (learning + transport/nav).
  IconData _videoControlItemIcon(VideoControlItem item) {
    // 自定义「快捷键」按钮没有固定图标：长相 = 当前绑定动作的图标（未绑定时是通用
    // 闪电图标）。这条与编辑器 chip 共用 [videoControlItemIcon]，两处永远同款。
    if (item.isCustomAction) {
      return videoControlItemIcon(item, bindings: _customActionBindings);
    }
    final VideoControlButton? legacy = item.legacyButton;
    if (legacy != null) return _videoControlButtonIcon(legacy);
    switch (item) {
      case VideoControlItem.playPause:
        return Icons.play_arrow_rounded;
      case VideoControlItem.back:
        return FushiIcons.back;
      case VideoControlItem.immersiveLock:
        return _immersiveLocked.value
            ? Icons.lock_outline
            : Icons.lock_open_outlined;
      case VideoControlItem.seekBackward:
        return Icons.fast_rewind;
      case VideoControlItem.seekForward:
        return Icons.fast_forward;
      case VideoControlItem.longSeekBackward:
      case VideoControlItem.longSeekForward:
        return videoControlItemIcon(item);
      case VideoControlItem.frameBackward:
        return FushiIcons.stepBackward;
      case VideoControlItem.frameForward:
        return FushiIcons.stepForward;
      case VideoControlItem.previousCue:
        return Icons.skip_previous;
      case VideoControlItem.nextCue:
        return Icons.skip_next;
      case VideoControlItem.replayCue:
        return Icons.replay_rounded;
      case VideoControlItem.fullscreen:
        // 移动端是转屏按钮（拍板台 P9AS-fvjJh）：竖着时「转横屏」画全屏字形，横着时
        // 「转竖屏」画竖屏手机字形。
        if (isMobilePlatform) {
          return _screenIsPortrait(context)
              ? FushiIcons.fullscreen
              : FushiIcons.portraitImage;
        }
        return Icons.fullscreen;
      case VideoControlItem.screenshot:
        return Icons.photo_camera_outlined;
      case VideoControlItem.ocrFrame:
        return FushiIcons.ocr;
      case VideoControlItem.statistics:
        return FushiIcons.statistics;
      // 图标按手动暂停旗换（[_studyClockManualPaused] 在 [_videoChromeToneListenable] 里）。
      case VideoControlItem.studyTimer:
        return _studyClockManualPaused.value
            ? FushiIcons.timerOff
            : FushiIcons.timer;
      case VideoControlItem.clipExport:
        return _clipExportIcon;
      case VideoControlItem.subtitleTrack:
        return Icons.subtitles;
      case VideoControlItem.audioTrack:
        return Icons.audiotrack;
      case VideoControlItem.previousEpisode:
        return Icons.skip_previous;
      case VideoControlItem.nextEpisode:
        return Icons.skip_next;
      case VideoControlItem.episodeList:
        return Icons.playlist_play;
      case VideoControlItem.previousChapter:
        return Icons.first_page;
      case VideoControlItem.nextChapter:
        return Icons.last_page;
      case VideoControlItem.chapterList:
        return Icons.format_list_numbered;
      case VideoControlItem.liveChat:
        return FushiIcons.forum;
      // 图标表达当前状态（同沉浸锁）：开 = 弹幕气泡，关 = 划掉的气泡。
      case VideoControlItem.danmaku:
        return appModel.prefsRepo.videoDanmakuEnabled
            ? FushiIcons.danmaku
            : FushiIcons.danmakuOff;
      // Non-chip special renders never reach here (filtered by isChipRenderable).
      case VideoControlItem.volume:
      case VideoControlItem.title:
      case VideoControlItem.positionIndicator:
      case VideoControlItem.speed:
      case VideoControlItem.subtitleList:
      case VideoControlItem.favoriteSentence:
      case VideoControlItem.settings:
        return Icons.tune;
      case VideoControlItem.customAction1:
      case VideoControlItem.customAction2:
      case VideoControlItem.customAction3:
      case VideoControlItem.customAction4:
        // 不可达：函数开头已委托 [videoControlItemIcon] 按绑定解析。
        return Icons.add;
    }
  }

  /// Tooltip for any chip-renderable [VideoControlItem].
  String _videoControlItemTooltip(VideoControlItem item) {
    // 自定义「快捷键」按钮：tooltip = 绑定动作的名字（未绑定时是「快捷键 N」槽位名）。
    if (item.isCustomAction) {
      return videoControlItemLabel(
        item,
        context,
        bindings: _customActionBindings,
      );
    }
    final VideoControlButton? legacy = item.legacyButton;
    if (legacy != null) return _videoControlButtonTooltip(legacy);
    switch (item) {
      case VideoControlItem.playPause:
        return t.video_control_play_pause;
      case VideoControlItem.back:
        return MaterialLocalizations.of(context).backButtonTooltip;
      case VideoControlItem.immersiveLock:
        return _immersiveLocked.value
            ? t.video_immersive_unlock
            : t.video_menu_lock;
      // 短 / 长步进的 tooltip（也是「⋯」菜单项文案）都带当前配置的秒数。
      case VideoControlItem.seekBackward:
        return t.video_control_seek_backward_seconds(
          seconds: _asbConfig.seekSeconds,
        );
      case VideoControlItem.seekForward:
        return t.video_control_seek_forward_seconds(
          seconds: _asbConfig.seekSeconds,
        );
      case VideoControlItem.longSeekBackward:
        return t.video_control_seek_backward_seconds(
          seconds: _asbConfig.longSeekSeconds,
        );
      case VideoControlItem.longSeekForward:
        return t.video_control_seek_forward_seconds(
          seconds: _asbConfig.longSeekSeconds,
        );
      case VideoControlItem.frameBackward:
        return t.shortcut_action_video_previous_frame;
      case VideoControlItem.frameForward:
        return t.shortcut_action_video_next_frame;
      case VideoControlItem.previousCue:
        return t.video_control_previous_cue;
      case VideoControlItem.nextCue:
        return t.video_control_next_cue;
      case VideoControlItem.replayCue:
        return t.shortcut_action_video_replay_current_subtitle;
      case VideoControlItem.fullscreen:
        if (isMobilePlatform) {
          return _screenIsPortrait(context)
              ? t.video_control_rotate_landscape
              : t.video_control_rotate_portrait;
        }
        return t.video_control_fullscreen;
      case VideoControlItem.screenshot:
        return t.video_control_screenshot;
      case VideoControlItem.ocrFrame:
        return t.video_control_ocr_frame;
      case VideoControlItem.statistics:
        return t.media_stats_title;
      // 文案是「按下去会怎样」（同小说计时键）。
      case VideoControlItem.studyTimer:
        return _studyClockManualPaused.value
            ? t.reader_stats_clock_resume
            : t.reader_stats_clock_pause;
      case VideoControlItem.clipExport:
        return _clipExportTooltip;
      case VideoControlItem.subtitleTrack:
        return t.video_control_subtitle_track;
      case VideoControlItem.audioTrack:
        return t.video_control_audio_track;
      case VideoControlItem.previousEpisode:
        return _liveChannel
            ? t.video_iptv_channel_previous
            : t.video_prev_episode;
      case VideoControlItem.nextEpisode:
        return _liveChannel ? t.video_iptv_channel_next : t.video_next_episode;
      case VideoControlItem.episodeList:
        return _liveChannel
            ? t.video_iptv_channel_list
            : t.video_control_episode_list;
      case VideoControlItem.previousChapter:
        return t.shortcut_action_video_previous_chapter;
      case VideoControlItem.nextChapter:
        return t.shortcut_action_video_next_chapter;
      case VideoControlItem.chapterList:
        return t.video_chapters;
      case VideoControlItem.liveChat:
        return t.video_live_chat_title;
      // tooltip 说「按下会怎样」：开着时提示隐藏，关着时提示显示。
      case VideoControlItem.danmaku:
        return appModel.prefsRepo.videoDanmakuEnabled
            ? t.video_control_danmaku_hide
            : t.video_control_danmaku_show;
      case VideoControlItem.volume:
      case VideoControlItem.title:
      case VideoControlItem.positionIndicator:
      case VideoControlItem.speed:
      case VideoControlItem.subtitleList:
      case VideoControlItem.favoriteSentence:
      case VideoControlItem.settings:
        return '';
      case VideoControlItem.customAction1:
      case VideoControlItem.customAction2:
      case VideoControlItem.customAction3:
      case VideoControlItem.customAction4:
        // 不可达：函数开头已委托 [videoControlItemLabel] 按绑定解析。
        return '';
    }
  }

  /// Activate any chip-renderable [VideoControlItem] (rail tap handler). Learning
  /// keys go through the legacy dispatcher; transport / nav keys call the same
  /// page methods the media_kit chrome uses, so behaviour is identical wherever
  /// the user places the button.
  void _activateVideoControlItem(
    VideoControlItem item,
    VideoPlayerController controller, {
    LayerLink? popoverLink,
    VideoControlSlot? sourceSlot,
  }) {
    // 自定义「快捷键」按钮，两种语义按是否绑过动作分流：
    //   · 已绑定 → 查**键盘 / 手柄用的同一张动作表**并执行。这里刻意不写第二套
    //     switch——[videoActionCallbacks] 已是「动作 → 本页具体操作」的唯一接线，屏幕
    //     按钮再抄一份就等于承诺两份实现永远一致（沉浸门控、防重入都在回调里）。
    //   · 未绑定 → 就地弹动作选择器配置它。播放器上只有第一个空槽会渲染成加号（见
    //     `_shouldRenderControlItem`），靠这条分流它才不至于变成按了没反应的死按钮。
    final int? slotIndex = item.customActionSlotIndex;
    if (slotIndex != null) {
      final ShortcutAction? action = _customActionBindings.actionAt(slotIndex);
      // 与其它控制条按钮一致：按一下续命控制条，否则 3s 到点隐藏、手指还在按钮上。
      // 弹选择器那条路尤其需要——弹窗期间控制条不该在背后自己消失。
      _pokeControlsVisible();
      if (action == null) {
        unawaited(_pickVideoCustomAction(slotIndex));
        return;
      }
      final VoidCallback? callback = videoActionCallbacks(
        _buildVideoShortcutActions(controller),
      )[action];
      // 表里没有该动作（动作在新版被删）时静默 no-op，不崩。
      if (callback == null) return;
      callback();
      return;
    }
    final VideoControlButton? legacy = item.legacyButton;
    if (legacy != null) {
      _activateVideoControlButton(
        legacy,
        popoverLink: popoverLink,
        sourceSlot: sourceSlot,
      );
      return;
    }
    switch (item) {
      case VideoControlItem.back:
        unawaited(_handleBackOrExit());
        break;
      case VideoControlItem.immersiveLock:
        _toggleImmersiveLock();
        break;
      case VideoControlItem.playPause:
        // TODO-1059：按播放/暂停按钮也续命控制条（否则 3s 到点隐藏、手指还在按钮 = 误触）。
        _pokeControlsVisible();
        unawaited(controller.playOrPause());
        break;
      case VideoControlItem.seekBackward:
        unawaited(_seekRelative(-_asbSeekMs));
        break;
      case VideoControlItem.seekForward:
        unawaited(_seekRelative(_asbSeekMs));
        break;
      case VideoControlItem.longSeekBackward:
        unawaited(_seekRelative(-_asbLongSeekMs));
        break;
      case VideoControlItem.longSeekForward:
        unawaited(_seekRelative(_asbLongSeekMs));
        break;
      case VideoControlItem.frameBackward:
        _pokeControlsVisible();
        unawaited(controller.frameStep(forward: false));
        break;
      case VideoControlItem.frameForward:
        _pokeControlsVisible();
        unawaited(controller.frameStep(forward: true));
        break;
      case VideoControlItem.previousCue:
        unawaited(
          controller.skipToPrevCueOrSeekBack(
            seekSeconds: _asbConfig.seekSeconds,
          ),
        );
        break;
      case VideoControlItem.nextCue:
        unawaited(
          controller.skipToNextCueOrSeekForward(
            seekSeconds: _asbConfig.seekSeconds,
          ),
        );
        break;
      case VideoControlItem.replayCue:
        // 与快捷键 videoReplayCurrentSubtitle 同一实现（回到本句开头并起播，
        // 续命控制条）。
        unawaited(_replayCurrentCueAndKeepControls());
        break;
      case VideoControlItem.fullscreen:
        // 移动端 = 转竖屏 / 转横屏（拍板台 P9AS-fvjJh），不进全屏路由（BUG-221）。
        if (isMobilePlatform) {
          _toggleVideoScreenOrientation();
          break;
        }
        // 控制条按钮属指针控制，沉浸锁定态走 full-controls 门控（非快捷键门控）。
        if (_immersiveAllowsFullControls) {
          final BuildContext? ctx = _videoControlsContext;
          if (ctx != null && ctx.mounted) {
            unawaited(_toggleVideoFullscreen(ctx));
          }
        }
        break;
      case VideoControlItem.screenshot:
        unawaited(_saveScreenshot());
        break;
      case VideoControlItem.ocrFrame:
        _ocrCurrentFrame();
        break;
      case VideoControlItem.statistics:
        _toggleVideoStatisticsPanel(sourceSlot: sourceSlot);
        break;
      case VideoControlItem.studyTimer:
        _toggleVideoStudyClockManualPause();
        break;
      case VideoControlItem.clipExport:
        unawaited(_toggleClipExport());
        break;
      case VideoControlItem.subtitleTrack:
        unawaited(_showSubtitleSourceMenu(controller, sourceSlot: sourceSlot));
        break;
      case VideoControlItem.audioTrack:
        _showAudioTrackMenu(controller, sourceSlot: sourceSlot);
        break;
      case VideoControlItem.previousEpisode:
        _stepEpisode(-1);
        break;
      case VideoControlItem.nextEpisode:
        _stepEpisode(1);
        break;
      case VideoControlItem.episodeList:
        _showEpisodeList();
        break;
      case VideoControlItem.previousChapter:
        _pokeControlsVisible();
        unawaited(
          _recordVideoJumpAround(
            controller.previousChapter,
            source: JumpSource.chapter,
          ),
        );
        break;
      case VideoControlItem.nextChapter:
        _pokeControlsVisible();
        unawaited(
          _recordVideoJumpAround(
            controller.nextChapter,
            source: JumpSource.chapter,
          ),
        );
        break;
      case VideoControlItem.chapterList:
        _showChapterPanel(controller, sourceSlot: sourceSlot);
        break;
      case VideoControlItem.liveChat:
        _toggleLiveChat();
        break;
      case VideoControlItem.danmaku:
        // 与设置面板「显示弹幕」开关同一出口（[_setVideoDanmakuEnabled]：只写
        // `video_danmaku_enabled` 偏好，加载或清空由 [_syncDanmakuPrefs] 响应）。
        _pokeControlsVisible();
        unawaited(
          _setVideoDanmakuEnabled(!appModel.prefsRepo.videoDanmakuEnabled),
        );
        break;
      // Non-chip / handled-by-legacy items never reach here.
      case VideoControlItem.volume:
      case VideoControlItem.title:
      case VideoControlItem.positionIndicator:
      case VideoControlItem.speed:
      case VideoControlItem.subtitleList:
      case VideoControlItem.favoriteSentence:
      case VideoControlItem.settings:
      // 不可达：函数开头已按绑定查 [videoActionCallbacks] 执行并 return。
      case VideoControlItem.customAction1:
      case VideoControlItem.customAction2:
      case VideoControlItem.customAction3:
      case VideoControlItem.customAction4:
        break;
    }
  }

  /// 底栏传输组：`[−Ns][上一句][play][下一句][+Ns]`，[play] 钉在几何正中（BUG-257）。
  ///
  /// 根因：旧底栏 `[时间] Spacer [seek 簇] Spacer [尾部按钮…]` 用两个 [Spacer] 在「时间」
  /// 与「尾部按钮」间均分，尾部按钮越多 seek 簇离整条几何中心越远 → play 偏左。改用
  /// 三区布局：左区时间、右区尾部按钮、居中 seek 簇，play 恒处几何中心、两侧
  /// seek 对称，与尾部按钮数量无关。桌面/移动共用本布局（仅控件类型与播放暂停按钮不同）。
  ///
  /// BUG-2792：三区不再 `Stack` 叠放（居中簇与右簇互不知道对方多宽、直接叠画）。
  ///
  /// BUG-2832：三区合成**一条** [VideoControlBar]——左簇 start、传输簇 center、右簇 end，
  /// 是同一个收起域。放得下时 play 照旧钉正中；放不下时先把 ±Ns 退成纯图标，再按
  /// [videoControlItemBarPriority] 把最不要紧的收进右端「⋯」。旧实现给三区各套
  /// `FittedBox(scaleDown)`，窄窗时整排传输键缩成米粒大，点击区远小于 48dp。
  Widget _centeredBottomControlBar(
    VideoPlayerController controller, {
    required bool desktop,
  }) {
    return VideoControlBar(
      // MD3 Expressive（2026-10-06 遮挡最小化）：每簇一颗紧凑悬浮小胶囊（左下播放 +
      // 时间、右下音量 / 字幕 / 倍速 / 全屏），没有整宽面板；移出播放器的动作常驻
      // 右下「⋯」。Apple 走自己的玻璃胶囊（[VideoAppleChromeBackdrop]），这里不画。
      clusterStyle: _m3eFloatingBarStyle(),
      moreButtonBuilder: (VoidCallback open) =>
          _videoBarMoreButton(open, desktop: desktop),
      singleActionButtonBuilder: (VideoBarMenuAction action) =>
          _videoBarSingleActionButton(action, desktop: desktop),
      onMenuOpenChanged: _onVideoBarMenuOpenChanged,
      entries: <VideoBarEntry>[
        // 左区：时间指示器 + bottomLeft 自定义按钮。
        ..._bottomSlotButtons(
          VideoControlSlot.bottomLeft,
          controller,
          desktop: desktop,
          cluster: VideoBarCluster.start,
        ),
        // 居中传输簇：从 bottomCenter slot 取真实顺序，默认
        // `[−Ns][上一句][play][下一句][+Ns]`。
        ..._bottomSlotButtons(
          VideoControlSlot.bottomCenter,
          controller,
          desktop: desktop,
          cluster: VideoBarCluster.center,
        ),
        // 右区：自定义按钮 + 音量 + 全屏（宽度变化不挤偏 play）。
        ..._bottomSlotButtons(
          VideoControlSlot.bottomRight,
          controller,
          desktop: desktop,
          cluster: VideoBarCluster.end,
        ),
        // 移出播放器的传输 / 学习动作：常驻右下「⋯」菜单。
        ..._foldedBarEntries(
          _controlLayout,
          controller,
          slot: VideoControlSlot.bottomRight,
          include: _kVideoBottomFoldedItems.contains,
        ),
      ],
    );
  }

  /// M3E 浮动工具栏的胶囊外形（底栏贴底、顶栏按钮组居中）。只服务 M3E 的顶栏 /
  /// 底栏 / 跳转记录组（Apple 的玻璃胶囊另画，见 [_VideoAppleChrome]）。
  VideoBarClusterStyle _m3eFloatingBarStyle({double verticalAlignment = 1}) {
    return videoM3eFloatingBarStyle(
      context,
      scale: _videoUiScale * _controlsDensityScale,
      verticalAlignment: verticalAlignment,
    );
  }

  /// 默认收进**右下**「⋯」的动作（传输 / 学习类）；其余移出播放器的动作进右上「⋯」
  /// （[_foldedBarEntries]）。
  static const Set<VideoControlItem> _kVideoBottomFoldedItems =
      <VideoControlItem>{
        VideoControlItem.seekBackward,
        VideoControlItem.seekForward,
        VideoControlItem.longSeekBackward,
        VideoControlItem.longSeekForward,
        VideoControlItem.previousCue,
        VideoControlItem.replayCue,
        VideoControlItem.nextCue,
        VideoControlItem.frameBackward,
        VideoControlItem.frameForward,
        VideoControlItem.favoriteSentence,
        VideoControlItem.customAction1,
        VideoControlItem.customAction2,
        VideoControlItem.customAction3,
        VideoControlItem.customAction4,
        VideoControlItem.speed,
        VideoControlItem.subtitleTrack,
        VideoControlItem.fullscreen,
      };

  /// 被用户布局**移出播放器**的动作，作为常驻「⋯」菜单项（[VideoBarEntry.folded]）
  /// 挂在 [slot] 那条栏尾：默认精简布局把不常用的按钮移出播放器，但动作仍一键可达；
  /// 用户在布局编辑器里把按钮拖回某个槽位，它就离开菜单、回到栏上。
  /// 标题 / 返回 / 播放 / 时间 / 音量不进菜单（钉死项或另有入口）。
  List<VideoBarEntry> _foldedBarEntries(
    VideoControlLayout layout,
    VideoPlayerController controller, {
    required VideoControlSlot slot,
    required bool Function(VideoControlItem item) include,
  }) {
    return <VideoBarEntry>[
      for (final VideoControlItem item in layout.removedItems)
        if (include(item) &&
            item != VideoControlItem.back &&
            item != VideoControlItem.title &&
            item != VideoControlItem.playPause &&
            item != VideoControlItem.positionIndicator &&
            item != VideoControlItem.volume &&
            // 弹幕开关只在用户亲手拖上播放器时出现（默认不出现，也不进「⋯」）；
            // 设置面板里另有同一个开关。
            item != VideoControlItem.danmaku &&
            // 识别当前画面同理：默认不出现、不进「⋯」，用户拖上播放器才有。
            item != VideoControlItem.ocrFrame &&
            item.isChipRenderable &&
            _shouldRenderControlItem(item))
          VideoBarEntry(
            cluster: VideoBarCluster.end,
            folded: true,
            menuAction: _videoBarMenuAction(item, controller, slot: slot),
            child: const SizedBox.shrink(),
          ),
    ];
  }

  /// 底栏时间指示器，前景走 chrome 固定亮色强调色（压固定深色 scrim，不随 colorScheme）。
  Widget _bottomPositionIndicator({required bool desktop}) {
    // 本方法只服务 M3E 底栏（[_centeredBottomControlBar]）；Apple 的时间见
    // [_VideoAppleChrome._appleTimeLabelStyle]。
    final TextStyle style = TextStyle(
      height: 1.0,
      fontSize: 12.0 * _videoUiScale,
      color: _videoChromeAccent(Theme.of(context).colorScheme),
    );
    final Player? player = _controller?.videoController?.player;
    if (player != null) {
      // MD3 Expressive：等宽数字（跳秒不左右抖）、中性前景，点按切「已播 / 剩余」
      // （偏好 [_videoTimeShowsRemaining]，见 [_toggleVideoTimeRemaining]）。
      // 时间读数是一枚 secondary tonal 小胶囊（半透明，M3E 关键处色块）；墨水屏
      // 保持纯白字。
      final bool eink = isEinkTheme(context);
      final ColorScheme chrome = videoM3eChromeScheme(
        Theme.of(context).colorScheme,
      );
      final double k = _videoUiScale * _controlsDensityScale;
      final Widget indicator = ValueListenableBuilder<bool>(
        valueListenable: _videoTimeShowsRemaining,
        builder: (BuildContext _, bool remaining, __) =>
            VideoM3ePositionIndicator(
              player: player,
              showRemaining: remaining,
              tooltip: t.video_time_remaining_toggle,
              onToggle: _toggleVideoTimeRemaining,
              style: TextStyle(
                height: 1.0,
                fontSize: 13.0 * k,
                fontWeight: FontWeight.w600,
                color: eink
                    ? videoChromeNeutralForeground
                    : chrome.onSecondaryContainer,
              ),
            ),
      );
      if (eink) return indicator;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: 4 * k),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: chrome.secondaryContainer.withValues(alpha: 0.6),
            shape: const StadiumBorder(),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 6 * k, vertical: 2 * k),
            child: indicator,
          ),
        ),
      );
    }
    return desktop
        ? MaterialDesktopPositionIndicator(style: style)
        : MaterialPositionIndicator(style: style);
  }

  /// 带可见标注的 seek 按钮（图标 + `−Ns`/`+Ns`）。media_kit 的 `MaterialCustomButton`
  /// 只接受单 icon、无可见文字，用户看不懂图标（BUG-257）；这里用 [InkWell] 自绘
  /// 图标 + 紧凑标注，颜色对齐 `buttonBarButtonColor`（cs.primary），仍带 [Tooltip]。
  ///
  /// TODO-1098：单击 seek 一次，长按连续 seek（[_VideoRepeatGestureButton]：先触发
  /// 一次 + 500ms 后每 100ms 一次，松手停）。画面区长按已被临时变速占用（speed.part），
  /// 这里只包按钮自身的手势，不影响画面层。
  Widget _seekLabelButton({
    required IconData icon,
    required String label,
    required String tooltip,
    required bool forward,
    required num seconds,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return _VideoRepeatGestureButton(
      onTrigger: onPressed,
      child: _seekLabelButtonContent(
        icon: icon,
        label: label,
        tooltip: tooltip,
        forward: forward,
        seconds: seconds,
        color: color,
        onTap: onPressed,
      ),
    );
  }

  /// [_seekLabelButton] 的视觉体（[InkWell] 单击 + 图标/标注）。抽出以便长按包装器
  /// [_VideoRepeatGestureButton] 复用同一视觉，单击路径不变。
  Widget _seekLabelButtonContent({
    required IconData icon,
    required String label,
    required String tooltip,
    required bool forward,
    required num seconds,
    required Color color,
    required VoidCallback onTap,
  }) => _chromeSkin.seekStepButton(
    this,
    icon: icon,
    label: label,
    tooltip: tooltip,
    forward: forward,
    seconds: seconds,
    color: color,
    onTap: onTap,
  );

  /// Apple 的 seek 键视觉体（[_VideoChromeSkin.seekStepButton]）。
  Widget _appleSeekStepGlyph({
    required String label,
    required String tooltip,
    required bool forward,
    required num seconds,
    required Color color,
    required VoidCallback onTap,
  }) {
    // Apple：AVKit 的 ±N 秒键是带数字的 SF 字形（gobackward.10 / goforward.30 …），
    // 不另挂文字标注；秒数 = 调用方给的 [seconds]（短步进取 seekSeconds，长步进取
    // longSeekSeconds）。
    // SF 没有对应数字字形的秒数由 [VideoAppleSeekGlyph] 在无数字圆箭头里叠数字。
    return FushiTooltip(
      message: tooltip,
      child: VideoAppleBarButton(
        onPressed: onTap,
        extent: _appleButtonExtent(
          _videoControlIconSize,
          desktop: _isDesktopVideoControls,
        ),
        child: VideoAppleSeekGlyph(
          forward: forward,
          seconds: seconds,
          size: _videoControlIconSize,
          color: color,
          semanticLabel: label,
        ),
      ),
    );
  }

  /// M3E 的 seek 键视觉体：图标 + 紧凑 `−Ns`/`+Ns` 标注。
  Widget _m3eSeekStepLabel({
    required IconData icon,
    required String label,
    required String tooltip,
    required Color color,
    required VoidCallback onTap,
  }) {
    return FushiTooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        customBorder: const StadiumBorder(),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 6 * _videoUiScale,
            vertical: 4 * _videoUiScale,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIcon(icon, size: _videoControlIconSize * 0.82, color: color),
              SizedBox(width: 2 * _videoUiScale),
              Text(
                label,
                style: TextStyle(
                  height: 1.0,
                  fontSize: 11.0 * _videoUiScale,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 逐帧后退 / 前进按钮（桌面专属，[_shouldRenderControlItem] 已门控）。图标按钮，
  /// 单击步进一帧，长按连续步进（[_VideoRepeatGestureButton]，与 seek 按钮同款节律）。
  /// [forward] true=下一帧、false=上一帧。底层 [VideoPlayerController.frameStep] 内部
  /// 先 pause 再走 mpv frame-step / frame-back-step。
  Widget _frameStepButton(
    VideoPlayerController controller, {
    required bool forward,
  }) {
    final IconData icon = forward
        ? FushiIcons.stepForward
        : FushiIcons.stepBackward;
    final String tooltip = forward
        ? t.shortcut_action_video_next_frame
        : t.shortcut_action_video_previous_frame;
    void trigger() {
      _pokeControlsVisible();
      unawaited(controller.frameStep(forward: forward));
    }

    return _VideoRepeatGestureButton(
      onTrigger: trigger,
      child: FushiTooltip(
        message: tooltip,
        child: _chromeSkin.frameStepShell(
          this,
          onTap: trigger,
          child: FushiIcon(
            icon,
            size: _videoControlIconSize * 0.9,
            color: _videoChromeButtonForeground(Theme.of(context).colorScheme),
          ),
        ),
      ),
    );
  }

  Widget _buildVideoControlButton(
    VideoPlayerController controller,
    VideoControlButton button, {
    required bool desktop,
    required VideoControlSlot slot,
  }) {
    final LayerLink? popoverLink = button == VideoControlButton.speed
        ? _controlPopoverLinkFor(slot, VideoControlItem.speed)
        : null;
    void onPressed() => _activateVideoControlButton(
      button,
      popoverLink: popoverLink,
      sourceSlot: slot,
    );
    final VideoControlItem? item = VideoControlItem.fromLegacy(button);
    final Widget controlButton = ListenableBuilder(
      listenable: _videoChromeToneListenable,
      builder: (BuildContext _, Widget? __) {
        Widget plain() => _chromeIconButton(
          icon: _videoControlButtonIcon(button),
          desktop: desktop,
          tone: item == null
              ? VideoM3eButtonTone.neutral
              : _videoControlItemTone(item),
          onPressed: onPressed,
        );
        // M3E：倍速≠1.0 时直接显示数值 tonal 胶囊（[_VideoChromeSkin.speedButton]）。
        if (button == VideoControlButton.speed) {
          return _chromeSkin.speedButton(
            this,
            onPressed: onPressed,
            plain: plain,
          );
        }
        return plain();
      },
    );
    if (popoverLink == null) return controlButton;
    return _controlPopoverAnchor(
      kind: _VideoControlPopoverKind.speed,
      link: popoverLink,
      desktop: desktop,
      sourceSlot: slot,
      sourceItem: VideoControlItem.speed,
      child: controlButton,
    );
  }

  IconData _videoControlButtonIcon(VideoControlButton button) {
    switch (button) {
      case VideoControlButton.speed:
        return Icons.speed;
      case VideoControlButton.subtitleList:
        return Icons.format_list_bulleted;
      case VideoControlButton.favoriteSentence:
        return Icons.star_border_rounded;
      case VideoControlButton.settings:
        return Icons.tune;
    }
  }

  String _videoControlButtonTooltip(VideoControlButton button) {
    switch (button) {
      case VideoControlButton.speed:
        return t.video_control_speed;
      case VideoControlButton.subtitleList:
        return t.video_control_subtitle_list;
      case VideoControlButton.favoriteSentence:
        return t.video_control_favorite_sentence;
      case VideoControlButton.settings:
        return t.video_control_settings;
    }
  }

  void _activateVideoControlButton(
    VideoControlButton button, {
    LayerLink? popoverLink,
    VideoControlSlot? sourceSlot,
  }) {
    switch (button) {
      case VideoControlButton.speed:
        _showSpeedMenu(popoverLink: popoverLink, sourceSlot: sourceSlot);
        break;
      case VideoControlButton.subtitleList:
        _toggleSubtitleJumpList();
        break;
      case VideoControlButton.favoriteSentence:
        unawaited(_toggleFavoriteCurrentCue());
        break;
      case VideoControlButton.settings:
        _showPlayerSettings(sourceSlot: sourceSlot);
        break;
    }
  }

  /// 系统底部安全区 inset（BUG-184 / TODO-658·BUG-383）：导航栏 / 手势条**真正可见时**
  /// 的物理高度，用来把进度条与底部按钮条抬离系统栏。视频打开后走 immersiveSticky 隐藏
  /// 导航栏，常态下系统栏不可见 → 返回 0（基线 [_videoBottomChromeBaseline] 仍保证进度条
  /// 不贴最底）；导航栏真显示（三键导航 / 上划临时唤出）时返回 `viewPadding.bottom`，进度
  /// 条随之上移避开（保 BUG-184 本意）。
  ///
  /// **为何先判 [_systemBarsVisible] 而非直接读 inset**（TODO-658 根因）：targetSdk 35
  /// 强制 edge-to-edge + 手势导航下，`viewPadding.bottom`（与 `padding.bottom` 同源，仅
  /// 差键盘）即便 immersiveSticky 已隐栏仍恒上报手势条高度，单读 inset 会把进度条永久顶高
  /// （BUG-370）。故用 [SystemChrome.setSystemUIChangeCallback] 喂的真实可见性当门控：隐栏
  /// 时直接归零，可见时才取物理 inset。桌面 [_systemBarsVisible] 恒 false（不注册回调）→
  /// 始终 0，桌面无系统栏，符合预期。
  double _videoBottomSystemInset() =>
      _systemBarsVisible ? MediaQuery.of(context).viewPadding.bottom : 0.0;

  /// 系统顶部安全区 inset（BUG-463）：把视频内顶栏（media_kit 控制条 [topButtonBar]）
  /// 抬离状态栏 / 刘海，否则顶栏左右按钮被遮挡、点不到（用户报「顶栏的按钮会被挡住」）。
  ///
  /// **为何顶栏需要而底栏另有 helper**：fork 的 [MaterialVideoControls] 只在**全屏**时给
  /// 顶栏 Column 套 `MediaQuery.padding` 顶部内缩（material.dart 的
  /// `isFullscreen ? MediaQuery.padding : EdgeInsets.zero`），窗口态外层 padding 恒
  /// `EdgeInsets.zero`。而移动端视频**永不进 media_kit 全屏路由**（BUG-221，
  /// [_toggleVideoFullscreen] 移动端 no-op）→ 顶栏始终落在窗口分支、顶部 inset 从不生效，
  /// 顶栏按钮永远贴 `y=0`，被状态栏 / 刘海盖住。故在 [_mobileControlsTheme] 的
  /// `topButtonBarMargin.top` 显式补这一段，与底栏 [_videoBottomSystemInset] 对称。
  ///
  /// **为何同时读 `padding` / `viewPadding` 并用 [_systemBarsVisible] 门控 top**
  /// （BUG-556）：immersiveSticky 隐栏后 `viewPadding.top` 仍可恒上报状态栏区高度，单读它
  /// 会把顶栏永久顶低一段空白；但 iOS 横竖屏切换 / 系统栏临时显隐期间，`padding.top`
  /// 也可能带着过渡态旧值，单读它会让顶栏“有时候”被下压到不准位置。故顶部与底栏
  /// [_videoBottomSystemInset] 对齐：只有系统栏真实可见时才吃 `viewPadding.top`，隐栏时
  /// 归零。左右 cutout 不受系统栏显隐影响，持续用 viewPadding/padding 逐边取 max。
  ///
  /// 左 / 右用 `max(16, padding/viewPadding.left/right)`：与浮动侧栏 [_mergeRailSafeAreaPadding] 同款
  /// 逐边取 max——横屏刘海手机（cutout 落在短边 = 左 / 右）下顶栏左 / 右按钮也避开刘海，
  /// 又不在无刘海时把默认 16 叠加成双重留白。几何收敛进纯函数 [videoTopBarMargin]
  /// （页面与测试同源调用）。
  EdgeInsets _videoTopBarMargin() => videoTopBarMargin(
    systemPadding: MediaQuery.of(context).padding,
    systemViewPadding: MediaQuery.of(context).viewPadding,
    systemBarsVisible: _systemBarsVisible,
    desktopCaptionInset: FushiDesktopTitleBar.immersiveCaptionInset,
  );

  /// 字幕动态避让的「进度条上缘」高度（BUG-238 / BUG-901）：控制条可见时字幕底缘对它取
  /// 下限（`max(bottomPadding, reserve)`，见 [VideoSubtitleOverlay]）。由当前平台真实控制条
  /// 几何加总（同名 getter 已 ×[_videoUiScale]），故随界面缩放一起变大——旧默认常量 56
  /// 既不随缩放、又低于默认基线 75，移动端 `max(75,56)=75` 把字幕留在被抬高的进度条
  /// 下面被遮。桌面进度条骑按钮行上沿 → 只让一个按钮行高（保 BUG-228 观感）；移动端
  /// 进度条整体被 [_mobileControlsTheme] 抬到按钮行上方 → 让出其**触摸热区上缘**（含轨道
  /// 上方那段透明可点区），字幕命中区整体清出 seek 命中区、不再挨太近误触（BUG-901）。
  ///
  /// 选集面板开着时字幕停在面板上方，不被压住（[videoSubtitleEpisodePanelReserve]）。
  double _subtitleControlsBottomReserve() => _episodeListVisible.value
      ? videoSubtitleEpisodePanelReserve(
          barReserve: _videoBarBottomReserve(),
          panelTop: _episodePanelBottom + _episodePanelHeight,
          topReserve: _subtitleControlsTopReserve(),
          viewportHeight: MediaQuery.sizeOf(context).height,
          fontSize:
              _subtitleStyle.fontSize *
              subtitleScreenScaleFactor(MediaQuery.sizeOf(context)),
        )
      : _videoBarBottomReserve();

  /// 播放条（按钮行 + 进度条热区）上缘离画面底边的高度。
  double _videoBarBottomReserve() {
    // 密度档（小窗 / 窄窗）把控制条整体缩小时，字幕避让必须按**缩小后**的几何算，
    // 否则字幕会停在一条已经不存在那么高的控制条上方、凭空浮起一截。控制条 theme
    // 与本处乘的是同一个 [_controlsDensityScale]，两边永远同一口径。
    final double densityScale = _controlsDensityScale;
    return videoSubtitleControlsReserve(
      isDesktop: _isDesktopVideoControls,
      // mini 档整行底部按钮被 theme 收掉（`bottomButtonBar` 传空，那档改用居中大三键），
      // 与下面 seek bar 两项同理必须按 0 算：否则小窗里控制条一「可见」（media_kit 仍
      // 会因 hover 翻 visible，尽管它在这一档一个像素都画不出来），字幕就为一条根本
      // 不存在的按钮行凭空上移一格——画面越小这一格越扎眼。
      // Apple：底栏玻璃胶囊把整组控件抬离底边（[_floatingChromeBottomLift]）——桌面几何以
      // 按钮行高为基准、移动端以离底基线为基准，抬升分别叠在这两项上。
      buttonBarHeight: _controlsDensity.showBottomButtonBar
          ? _videoButtonBarHeight * densityScale + _videoGeometryButtonBarLift
          : 0,
      seekBarButtonGap: _videoSeekBarButtonGap * densityScale,
      // BUG-901：用**触摸热区全高**（进度条真正可点目标，含可见轨道上方那段透明 seek
      // 命中区）+ 呼吸间距，让字幕命中区整体骑在进度条整段可点区上方，与 seek 不重叠。
      // 只让可见轨道高（旧 TODO-568）会让字幕落进那段透明热区、两命中区在同一竞技场误触。
      // BUG-1224：必须取**当前平台 theme 真实生效**的热区高（桌面 36 不随缩放 / 移动
      // 40×缩放），并减去桌面把进度条下压骑按钮行上沿的重叠量，才是真的热区上缘。
      // mini 档整条进度条被 theme 关掉（`displaySeekBar: false`，进度改由视频最下方
      // 那条细线承担），此时热区高必须按 0 算——否则字幕会为一条根本没画出来的
      // 进度条让出三四十像素，小窗里那是画面高度的一大截。
      // Apple 桌面（方案 C）：进度条在底部单行条里，热区不高出按钮行，只让按钮行。
      seekBarContainerHeight: _controlsDensity.showSeekBar
          ? _chromeSkin.standaloneSeekBarExtent(
              this,
              _activeSeekBarContainerHeight * densityScale,
            )
          : 0,
      seekBarBottomButtonBarOverlap: _controlsDensity.showSeekBar
          ? _chromeSkin.standaloneSeekBarExtent(
              this,
              _activeSeekBarButtonBarOverlap * densityScale,
            )
          : 0,
      subtitleBreathingGap: _videoSubtitleSeekBarBreathingGap * densityScale,
      bottomChromeBaseline: _videoGeometryBottomBaseline,
      bottomSystemInset: _videoBottomSystemInset(),
    );
  }

  /// 字幕动态避让的「顶栏下缘」高度（BUG-1069）：控制条可见时**顶部锚字幕**顶缘对它取
  /// 下限（`max(用户顶距, reserve)`，见 [VideoSubtitleOverlay._paddingFor]），躲开视频内嵌
  /// 顶栏（标题栏 + 右上角菜单，替代被删的 AppBar，BUG-102），避免字幕把 UI 盖住。与
  /// [_subtitleControlsBottomReserve] 对称：顶栏下缘 = 顶部系统 inset（`_videoTopBarMargin`，
  /// 桌面为 0；移动端抬离状态栏/刘海）+ 一个（已缩放）按钮行高 + 字幕呼吸间距。
  double _subtitleControlsTopReserve() {
    final double densityScale = _controlsDensityScale;
    return videoSubtitleControlsTopReserve(
      // mini 档没有顶栏（theme 传空 `topButtonBar`），顶部锚字幕不该为它让位。
      buttonBarHeight: _controlsDensity.showTopBar
          ? _videoButtonBarHeight * densityScale
          : 0,
      topSystemInset: _videoTopBarMargin().top,
      subtitleBreathingGap: _videoSubtitleSeekBarBreathingGap * densityScale,
    );
  }

  /// 设置音画延迟（毫秒）：即时调 controller（字幕 cue 同步偏移立即生效，BUG-373：
  /// controller 侧 [VideoPlayerController.setDelayMs] 已立即重算当前 cue + notify）+
  /// 持久化到 VideoBook.delayMs（换集复用、跨重启保留）+ 刷新面板显示 + 左上角 OSD
  /// 即时反馈（BUG-373：与调速 [Icons.speed] 同范式，让快速设置面板外也看得到调整生效）。
  Future<void> _setDelayMs(int delayMs) async {
    final int clamped = delayMs.clamp(
      -kVideoSubtitleDelayLimitMs,
      kVideoSubtitleDelayLimitMs,
    );
    if (clamped == _delayMs) return;
    _delayMs = clamped;
    _controller?.setDelayMs(clamped);
    // BUG-373：左上角 OSD 即时反馈。带显式正负号（与面板内 +N ms 回显一致），
    // 让用户在不打开快速设置面板时也能看到字幕同步已调整、调多少。
    final String signed = clamped >= 0 ? '+$clamped' : '$clamped';
    _showOsd(t.video_subtitle_delay_osd(ms: signed), icon: Icons.sync_outlined);
    // 对齐产物生效期间的微调只在本次会话生效：落盘会写进系列级调轴，把同系列其它
    // 没对齐的集一起推歪；而对齐产物重进时本来就按 0 起算。卡片片段回看中的调轴
    // 同样只在本次生效（BUG-3490）。
    if (_primarySubtitleAligned) {
      if (mounted) setState(() {});
      return;
    }
    // 同系列调轴记忆（schema v52）：合集内调轴写系列级，全系列共享；单文件视频仍走
    // per-book；远端流按稳定远端 uid 落带戳偏好 + 上报 host。所有调轴入口（z/x 微调、
    // asbplayer 对齐、面板滑条/输入/自动对轴）都汇聚到此，落点由来源决定
    // （[_VideoPlaybackDriver.savePrimaryDelay]）。卡片片段回看中暂存、继续观看时补存
    // （BUG-3490）：落点与键在切换当时捕获。
    final _VideoPlaybackDriver driver = _driver;
    final _PlaybackChoiceKey key = _playbackChoiceKey(_currentProgressKey);
    await _saveReviewableChoice(
      _ReviewChoiceKind.primaryDelay,
      () => driver.savePrimaryDelay(clamped, key),
    );
    if (mounted) setState(() {});
  }

  /// 设置**副字幕**独立调轴（毫秒，TODO-2837）：null = 清除独立值、回到跟随主字幕
  /// [_delayMs]。即时调 controller（副字幕活动集立即按新轴重算）+ 两层持久化镜像
  /// [_setDelayMs]（合集内写系列级、否则写 per-book）+ 左上角 OSD 即时反馈。
  ///
  /// 「重置为跟随」在合集内**两层都清**（系列级 + 本集 per-book）：决议是
  /// `系列级 ?? per-book`，只清系列级会让本集在单集时代留下的旧独立值复活——
  /// 「跟随」的语义是两层皆 null，一次写干净，不留特例。
  Future<void> _setSecondaryDelayMs(int? delayMs) async {
    final int? clamped = delayMs?.clamp(-600000, 600000);
    if (clamped == _secondaryDelayMs) return;
    _secondaryDelayMs = clamped;
    _controller?.setSecondaryDelayMs(clamped);
    if (clamped == null) {
      _showOsd(
        t.video_subtitle_secondary_delay_follow_osd,
        icon: Icons.sync_outlined,
      );
    } else {
      final String signed = clamped >= 0 ? '+$clamped' : '$clamped';
      _showOsd(
        t.video_subtitle_secondary_delay_osd(ms: signed),
        icon: Icons.sync_outlined,
      );
    }
    // 卡片片段回看中暂存、继续观看时补存（BUG-3490）：落点与键在切换当时捕获。
    final _VideoPlaybackDriver driver = _driver;
    final _PlaybackChoiceKey key = _playbackChoiceKey(_currentProgressKey);
    await _saveReviewableChoice(
      _ReviewChoiceKind.secondaryDelay,
      () => driver.saveSecondaryDelay(clamped, key),
    );
    if (mounted) setState(() {});
  }

  /// 视频页此刻该锁的方向集（拍板台 P9AS-fvjJh）：本次会话按过转屏按钮就用它，否则
  /// 用「记住的作品方向」，再否则按「进入视频时的方向」设置（默认横屏）。判据在纯
  /// Dart 的 [resolveVideoOrientationLock]。
  VideoOrientationLock get _videoOrientationLock => resolveVideoOrientationLock(
    entry: VideoEntryOrientation.fromStorage(
      appModel.prefsRepo.videoEntryOrientation,
    ),
    override: _orientationOverride ?? _rememberedOrientation,
    videoAspectRatio: _videoAspectRatio,
  );

  /// TODO-099 → 拍板台 P9AS-fvjJh：按 [_videoOrientationLock] 锁本页方向（移动端）。
  /// 只锁本页，不动全 app 默认方向策略（保护竖排小说能竖屏）；退出由
  /// [_restoreOrientationOnExit] 还原。方向集**只**来自 [videoDeviceOrientationsFor]：
  /// 永不空列表（BUG-221 病根）、永不倒置。已释放显示态的页不再改方向（BUG-2105）。
  /// 桌面门控 no-op（桌面窗口不走设备方向）。
  Future<void> _applyVideoOrientationLock() async {
    if (!isMobilePlatform) return;
    if (!VideoDisplayClaim.owns(this)) return;
    await SystemChrome.setPreferredOrientations(
      videoDeviceOrientationsFor(_videoOrientationLock),
    );
  }

  // 竖屏查词卡（拍板台 P9AS-fvjJh 设计图 C）：竖屏时查词卡从底部升起，收起半屏、
  // 拉满到视频下沿，几何由 portrait.part.dart 给。
  @override
  bool get lookupHostForcesBottomDock => _portraitLookupDock;

  @override
  double lookupHostDockedHeight(Size screen) =>
      _portraitLookupSheetHeight(screen);

  @override
  double lookupHostDockTopReserve(Size screen) =>
      _portraitLookupTopReserve(screen);

  /// Android 普通竖屏保留可读状态栏。横屏、沉浸锁和其他移动平台保持沉浸。
  /// 图标深浅不在这里设，由 [build] 里的 [FushiTitleBarColorScope] 按页顶颜色派生。
  bool _portraitBars = false;

  Future<void> _applyVideoImmersiveMode() async {
    if (!isMobilePlatform) return;
    if (!VideoDisplayClaim.owns(this)) return;
    final bool visible = _portraitBars && !_immersiveLocked.value;
    if (visible) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  /// TODO-099: 退出视频页时还原为 app 默认允许态（竖屏 + 两个横屏，
  /// 与 [main] 初始化一致），而非空列表（空列表会放开 4 向含倒置）。在
  /// 同步 [dispose] 里可靠还原，不把阅读器 / 首页锁死在横屏。桌面门控 no-op。
  Future<void> _restoreOrientationOnExit() async {
    if (!isMobilePlatform) return;
    await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  /// BUG-2105：释放本页对**进程级显示态**的所有权，并**仅在本页是最后一个持有者时**
  /// 还原它们（系统栏可见性回调 / 屏幕方向允许态 / macOS 交通灯）。
  ///
  /// 三件都是进程唯一的全局单槽，谁最后设谁生效。换集的窗口模式分支
  /// （[_VideoEpisode._switchEpisode]）用 `pushReplacement`，Flutter 语义下旧路由要等
  /// 新页入场动画结束才被移除并 `dispose` —— 于是真实顺序是「新页 initState 认领并设好
  /// 三件 → 旧页 dispose」。旧实现在 dispose 里无条件还原，等于把新页刚设的显示态掀掉：
  /// 方向集被放宽成含 `portraitUp`（移动端开着自动旋转锁定时会退回用户锁定的竖屏，
  /// 观感就是「换集后掉出全屏播放」）、系统栏可见性回调被置空（此后
  /// [_systemBarsVisible] 再不更新，进度条 / 字幕避让几何回到 BUG-383 的错态）。
  ///
  /// 判据交给 [VideoDisplayClaim.release]（纯 Dart 登记表，真值可单测），这里只消费
  /// 布尔结论，不在页面里手写「还有没有别人持有」。释放幂等：`release` 对没认领过的
  /// owner 返回 false。
  void _releaseVideoDisplayClaim() {
    if (!VideoDisplayClaim.release(this)) return;
    // TODO-658/BUG-383: 摘除系统栏可见性回调（全局单例，避免退页后仍回调已释放 State）。
    if (isMobilePlatform) {
      unawaited(SystemChrome.setSystemUIChangeCallback(null));
      unawaited(setHomeShellSystemUiMode());
    }
    // TODO-099: 还原屏幕方向允许态（移动端），不把其他页锁死在横屏；桌面 no-op。
    unawaited(_restoreOrientationOnExit());
    // 这里曾与 initState 对称地恢复 macOS 交通灯（BUG-973）。交通灯现在是全局
    // 永久隐藏（`main()` 的 `windowButtonVisibility: false`），退视频页恢复它们
    // 等于让三个系统圆点重新压在自绘顶栏上，故整条删除。
  }

  Future<void> _setLockWindowAspectRatio(bool value) async {
    if (_lockWindowAspectRatio == value) return;
    _lockWindowAspectRatio = value;
    await appModel.prefsRepo.setVideoLockWindowAspectRatio(value);
    await _syncWindowAspectRatioLock();
    if (mounted) setState(() {});
  }

  /// 窗口 Video 的 fit 变化会经 media_kit 的 videoViewParametersNotifier 通知全屏
  /// 路由重建。面板手动切换和 [_onPlaybackPrefsChanged] 都只需重建窗口侧。
  Future<void> _setVideoFitMode(VideoFitMode mode) async {
    if (_videoFitMode == mode) return;
    _videoFitMode = mode;
    await appModel.prefsRepo.setVideoFitMode(mode);
    if (mounted) setState(() {});
  }

  /// 切 HDR / 10-bit 输出模式：落盘 + 控制器当场重判（不重建播放器）。
  Future<void> _setVideoHdrOutputMode(VideoHdrOutputMode mode) async {
    if (_videoHdrOutputMode == mode) return;
    _videoHdrOutputMode = mode;
    _controller?.configureHdrOutput(mode: mode);
    await appModel.prefsRepo.setVideoHdrOutputMode(mode);
  }

  /// 「YouTube 画质」目标：落盘；网页档（Windows 上 YouTube 走站点播放器）当场下发给站点
  /// 播放器重选档位。mpv 路径播放中换档走画质侧栏，这里的目标对下次打开生效。
  Future<void> _setYoutubeQualityTargetHeight(int height) async {
    await appModel.prefsRepo.setYoutubeQualityTargetHeight(height);
    await _driver.setQualityTarget(height);
  }

  /// Persist + apply a new 9-slot control button layout (TODO-274/312 phase 2).
  /// This is the single write path the quick-settings editor calls; it stores
  /// the v3 layout (same pref key, auto-migrating old v1/v2 blobs). Keep the
  /// notifier update before persistence so the active controls rebuild
  /// immediately after quick settings or the on-player editor saves.
  Future<void> _setVideoControlLayout(VideoControlLayout layout) async {
    _controlLayoutNotifier.value = layout;
    await appModel.prefsRepo.setVideoControlLayout(layout);
    if (mounted) setState(() {});
  }

  /// 落盘 + 即时生效沉浸布局；null = 恢复默认（清空存值，回到按普通布局派生）。与
  /// [_setVideoControlLayout] 同款：先推 notifier 再持久化。
  Future<void> _setVideoImmersiveControlLayout(
    VideoImmersiveControlLayout? layout,
  ) async {
    _immersiveControlLayoutJson.value = layout?.encode() ?? '';
    await appModel.prefsRepo.setVideoImmersiveControlLayout(layout);
    if (mounted) setState(() {});
  }

  /// 落盘 + 即时生效「快捷键 1..4」按钮的新绑定。与 [_setVideoControlLayout] 同款：
  /// 先推 notifier（控制层与全屏子树立刻重建，图标/行为当场变），再持久化。
  Future<void> _setVideoCustomActionBindings(
    VideoCustomActionBindings bindings,
  ) async {
    _customActionBindingsNotifier.value = bindings;
    await appModel.prefsRepo.setVideoCustomActionBindings(bindings);
    if (mounted) setState(() {});
  }

  /// 在播放器上直接点空的「快捷键 N」按钮 → 就地选动作。手机上最短的配置路径：
  /// 看得见、点得到、当场配好，不用先翻进设置面板找控件编辑器。选择器与编辑器共用
  /// [showVideoCustomActionPicker]，列表与选中态两处必然一致。
  ///
  /// guardOverlay：弹窗走 root navigator 会夺走视频键盘焦点，任何退出路径（选完 /
  /// Esc / 点外部 / 抛异常）都必须归还，否则关掉弹窗后空格等快捷键要等到下次点画面
  /// 才恢复——这是本页所有覆盖层的既有范式（见 [_openSubtitleWaveformAlign]）。
  Future<void> _pickVideoCustomAction(int slotIndex) async {
    final ShortcutAction? current = _customActionBindings.actionAt(slotIndex);
    final VideoCustomActionPick? pick = await _focusOwnership.guardOverlay(
      () => showVideoCustomActionPicker(
        context: context,
        slotNumber: slotIndex + 1,
        current: current,
      ),
    );
    // null = 取消（点外部 / 返回键）；显式选「不绑定」是 VideoCustomActionPick(null)。
    if (pick == null || !mounted) return;
    final VideoCustomActionBindings next = _customActionBindings.withAction(
      slotIndex,
      pick.action,
    );
    if (next == _customActionBindings) return;
    await _setVideoCustomActionBindings(next);
  }

  // 原 `_showVideoControlEditOverlay`（TODO-440 画面内拖拽编辑入口）已删：旧面板只
  // 声明了 onEditControlsOnscreen 参数从未渲染入口，方法早已不可达；schema 投影版
  // 不再保留死参数。关闭路径（_hideVideoControlEditOverlay）仍被浮层互斥逻辑使用。
  void _hideVideoControlEditOverlay({bool revealControls = true}) {
    if (!_videoControlEditMode.value) return;
    _videoControlEditMode.value = false;
    if (revealControls) _pokeControlsVisible();
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
  }

  Future<void> _clearWindowAspectRatioLock() async {
    if (!isDesktopPlatform || _appliedWindowAspectRatio == null) return;
    _appliedWindowAspectRatio = null;
    try {
      await windowManager.setAspectRatio(0);
    } catch (e, stack) {
      ErrorLogService.instance.log('VideoFushi.windowAspect.clear', e, stack);
    }
  }

  Future<void> _setAsbConfig(VideoAsbplayerConfig config) async {
    _asbConfig = config;
    await appModel.prefsRepo.setVideoAsbplayerConfig(
      VideoAsbplayerConfig.encode(config),
    );
    if (mounted) setState(() {});
  }

  /// BUG-2691：DV Profile 5 片源在纹理渲染器不会重整的平台（Linux 系统 libmpv）上
  /// 会紫绿反色，至少告诉用户这不是片子坏了。每次由假变真提示一次（换集会重新判断）。
  void _onDolbyVisionColorsUnsupportedChanged() {
    final VideoPlayerController? controller = _controller;
    if (controller == null ||
        !controller.dolbyVisionColorsUnsupportedNotifier.value) {
      return;
    }
    _showOsd(
      t.video_dolby_vision_colors_unsupported,
      severity: ToastSeverity.warning,
      prominent: true,
    );
  }

  Future<void> _syncWindowAspectRatioLock() async {
    if (!isDesktopPlatform) return;
    // 小窗的比例锁与窗口尺寸由小窗服务自己管（换集 / 换源后画面比例变了要连外框
    // 一起重算），且**不看**用户那个「窗口跟随视频比例」偏好——小窗本来就是按比例
    // 摆的。排在下面的早退之前，否则偏好关着时小窗永远拿不到新比例。
    await _syncMiniWindowAspectRatio();
    final VideoPlayerController? controller = _controller;
    if (!_lockWindowAspectRatio || controller == null) {
      await _clearWindowAspectRatioLock();
      return;
    }
    final int? width = controller.videoWidth;
    final int? height = controller.videoHeight;
    if (width == null || height == null || width <= 0 || height <= 0) return;
    final double aspectRatio = width / height;
    if (_appliedWindowAspectRatio != null &&
        (_appliedWindowAspectRatio! - aspectRatio).abs() < 0.0001) {
      return;
    }
    _appliedWindowAspectRatio = aspectRatio;
    try {
      await windowManager.setAspectRatio(aspectRatio);
    } catch (e, stack) {
      ErrorLogService.instance.log('VideoFushi.windowAspect.set', e, stack);
    }
  }

  /// 持久化字幕外观并刷新 overlay（纯 Flutter overlay，不碰 mpv）。
  /// TODO-1105：持久化「尊重 .ass 自带样式」开关并重建，使字幕 overlay 即时按新开关渲染。
  /// 遮蔽态「悬停 / 点击显形」总闸（设置面板 / 全局设置页共用）：落盘后重建本页，
  /// overlay 立刻按新值决定悬停 / 点击是否还能揭开遮蔽。
  Future<void> _setVideoSubtitleObscureReveal(bool value) async {
    await appModel.prefsRepo.setVideoSubtitleObscureReveal(value);
    if (!mounted) return;
    _rebuild(() {});
  }

  /// 副字幕「临时显形」开关，同 [_setVideoSubtitleObscureReveal]。
  Future<void> _setVideoSecondarySubtitleObscureReveal(bool value) async {
    await appModel.prefsRepo.setVideoSecondarySubtitleObscureReveal(value);
    if (!mounted) return;
    _rebuild(() {});
  }

  Future<void> _setVideoRespectAssStyle(bool value) async {
    await appModel.prefsRepo.setVideoRespectAssStyle(value);
    if (!mounted) return;
    _rebuild(() {});
  }

  Future<void> _persistSubtitleStyle(VideoSubtitleStyle style) async {
    // 写 notifier 即刷新字幕 overlay（video-36f），不再整页 setState。
    _subtitleStyle = style;
    await appModel.prefsRepo.setVideoSubtitleStyle(
      VideoSubtitleStyle.encode(style),
    );
  }

  /// 切换字幕模糊（'B' 热键 + 设置面板共用）。TODO-840 Part B：在「模糊」与「不遮蔽」
  /// 之间切换——若当前是模糊则关掉，否则置为模糊（从隐藏态按 B 也回到模糊，符合「B 管
  /// 模糊」直觉）。隐藏态由 [_toggleSubtitleHide] / [_cycleSubtitleObscure] 管理。
  Future<void> _toggleSubtitleBlur() async {
    final VideoSubtitleObscureMode next =
        appModel.prefsRepo.videoSubtitleObscureMode ==
            VideoSubtitleObscureMode.blur
        ? VideoSubtitleObscureMode.none
        : VideoSubtitleObscureMode.blur;
    await _setSubtitleObscureMode(next);
  }

  /// 循环字幕遮蔽三态（Shift+B，TODO-840 Part B）：不遮蔽 → 模糊 → 隐藏 → …。
  Future<void> _cycleSubtitleObscure() async {
    await _setSubtitleObscureMode(
      appModel.prefsRepo.videoSubtitleObscureMode.next,
    );
  }

  /// 开/关「隐藏主字幕」（H，TODO-840 Part B）：隐藏态按 H 回到不遮蔽，否则置为隐藏。
  Future<void> _toggleSubtitleHide() async {
    final VideoSubtitleObscureMode next =
        appModel.prefsRepo.videoSubtitleObscureMode ==
            VideoSubtitleObscureMode.hide
        ? VideoSubtitleObscureMode.none
        : VideoSubtitleObscureMode.hide;
    await _setSubtitleObscureMode(next);
  }

  /// 落盘字幕遮蔽模式并刷新页面 overlay（热键 + 快速设置面板共用，TODO-840 Part B）。
  ///
  /// **先刷 UI、再等落盘**：[PreferencesRepository.setPrefs] 的同步段已把两个 key 一起
  /// 写进内存缓存，故 setState 这一帧 getter 就返回完整的新三态。旧写法 `await 落盘;
  /// setState()` 让按键到画面变化白等一次 sqlite 事务提交（Windows/WAL 实测中位 12.3ms、
  /// p90 20ms、最坏 113ms，真实繁忙库上还得排在在途写之后）——用户报的「切换遮罩模式
  /// 好卡」的一半。Future 仍 await 住：落盘失败照旧抛给调用方，不吞异常。
  Future<void> _setSubtitleObscureMode(VideoSubtitleObscureMode mode) async {
    final Future<void> persisted = appModel.prefsRepo
        .setVideoSubtitleObscureMode(mode);
    if (mounted) setState(() {});
    await persisted;
  }

  /// 循环**副字幕**遮蔽三态（Shift+G，TODO-1382）：不遮蔽 → 模糊 → 隐藏 → …。
  Future<void> _cycleSecondarySubtitleObscure() async {
    await _setSecondarySubtitleObscureMode(
      appModel.prefsRepo.videoSecondarySubtitleObscureMode.next,
    );
  }

  /// 开/关「隐藏副字幕」（Shift+H，TODO-1382）：隐藏态再按回到不遮蔽，否则置为隐藏。
  Future<void> _toggleSecondarySubtitleHide() async {
    final VideoSubtitleObscureMode next =
        appModel.prefsRepo.videoSecondarySubtitleObscureMode ==
            VideoSubtitleObscureMode.hide
        ? VideoSubtitleObscureMode.none
        : VideoSubtitleObscureMode.hide;
    await _setSecondarySubtitleObscureMode(next);
  }

  /// 落盘副字幕遮蔽模式并刷新页面 overlay（热键 + 快速设置面板共用，TODO-1382）。
  /// 先刷 UI 再等落盘，理由与主字幕 [_setSubtitleObscureMode] 同构。
  Future<void> _setSecondarySubtitleObscureMode(
    VideoSubtitleObscureMode mode,
  ) async {
    final Future<void> persisted = appModel.prefsRepo
        .setVideoSecondarySubtitleObscureMode(mode);
    if (mounted) setState(() {});
    await persisted;
  }

  /// **一键画质档位应用**（无/低/中/高/极高）：原子写两套正交状态——mpv 内置缩放开关
  /// （[highQuality] → videoMpvConfig）+ GLSL 启用集（[enabledNames] →
  /// videoShadersEnabled），由 [_syncPlayerRenderPrefs] 实时生效。
  ///
  /// 着色器文件已由着色器视图在调用本方法前下载到目录；这里只负责持久化 + 应用。
  /// highQuality 关时旁路 GLSL（与既有 onApplyShaders/onMpvConfigChanged 同语义）。
  Future<void> _applyShaderTier(
    bool highQuality,
    List<String> enabledNames,
  ) async {
    final VideoMpvConfig cfg = VideoMpvConfig.decode(
      appModel.prefsRepo.videoMpvConfig,
    ).copyWith(highQuality: highQuality);
    await appModel.prefsRepo.setVideoMpvConfig(VideoMpvConfig.encode(cfg));
    await appModel.prefsRepo.setVideoShadersEnabled(
      encodeEnabledShaders(enabledNames),
    );
    await _playerRenderPrefsSync;
  }

  /// 最近一次 [_syncPlayerRenderPrefs]；设置面板写完偏好后等它，返回时已经生效。
  Future<void> _playerRenderPrefsSync = Future<void>.value();

  /// 把此刻生效的 mpv 配置与着色器下发给播放器，排在上一次之后（先后两次不交错，最后生效
  /// 的恒是最新值）。
  Future<void> _syncPlayerRenderPrefs() {
    final Future<void> previous = _playerRenderPrefsSync;
    Future<void> run() async {
      // 上一次失败由等它的人收到，这一次照做。
      await previous.then<void>((_) {}, onError: (Object _) {});
      await _applyPlayerRenderPrefs();
    }

    return _playerRenderPrefsSync = run();
  }

  Future<void> _applyPlayerRenderPrefs() async {
    final VideoPlayerController? controller = _controller;
    if (!mounted || controller == null) return;
    final VideoMpvConfig cfg = VideoMpvConfig.decode(_prefs.videoMpvConfig);
    await controller.applyMpvConfig(cfg);
    if (!mounted || !identical(controller, _controller)) return;
    // 音量上限变了，实际音量跟着变：显示跟上。用户存的音量不动（上限不是他调的音量）。
    _syncVolumeDisplay(controller.muted ? 0.0 : controller.requestedVolume);
    final List<String> paths = cfg.highQuality
        ? await resolveEnabledShaderPaths(
            decodeEnabledShaders(_prefs.videoShadersEnabled),
          )
        : const <String>[];
    if (!mounted || !identical(controller, _controller)) return;
    await controller.applyShaders(paths);
  }

  /// 着色器「对比原画」：切换旁路态（临时关掉着色器看原画，再切回），保留启用集。
  /// B：缺效果预览/对比——桌面控制条对比按钮 + `C` 快捷键都走这里，OSD 提示当前态。
  Future<void> _toggleShaderCompare() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final bool bypassed = await controller.toggleShaderBypass();
    if (!mounted) return;
    _showOsd(
      bypassed
          ? t.video_shader_showing_original
          : t.video_shader_showing_shaded,
    );
  }

  /// 连按时取控制器当前待落地目标，避免把缓冲前的旧位置提示给用户。
  Future<void> _seekFromShortcut(
    VideoPlayerController controller,
    int deltaMs,
  ) async {
    await controller.seekRelative(deltaMs);
    if (!mounted || !identical(_controller, controller)) return;
    final String? label = _videoJumpPositionLabel(
      controller,
      // 步进带小数秒时位置也显示到毫秒，否则跳了 0.125 秒 HUD 却纹丝不动。
      withMilliseconds: deltaMs % 1000 != 0,
    );
    if (label != null) _showOsd(label);
  }

  /// 相对当前位置 seek（±[deltaMs]，底部胶囊条 / 快捷键共用）。每次都唤醒控制条并
  /// 重置自动隐藏计时（BUG-175 ②；底部 ±N 按钮是 tap，media_kit 也不重置计时）。
  Future<void> _seekRelative(int deltaMs) async {
    _pokeControlsVisible();
    await _controller?.seekRelative(deltaMs);
  }

  /// 细进度条落点（`0..1`）→ 绝对 seek（[VideoSlimProgressBar.onSeekFraction]）。
  ///
  /// 走 `controller.seekMs` 而**不是** media_kit 的 `player.seek`：后者绕过本仓
  /// controller，seek 在途保护与字幕权威同步都不会跟着走（BUG-796 就是这么来的，
  /// 常规进度条那条路是在 `onSeekEnd` 里补 [VideoPlayerController.notifyExternalSeek]
  /// 才补回来的；`seekMs` 内部两件事都做了，不需要再补）。
  ///
  /// 刻意**不** [_pokeControlsVisible]：这条线存在的意义就是「控制条不在时也能操作」，
  /// 点一下就把整条控制条唤起来，等于每次跳转都重新糊一次画面。
  Future<void> _seekToProgressFraction(double fraction) async {
    final VideoPlayerController? controller = _controller;
    final int? durationMs = controller?.durationMs;
    if (controller == null || durationMs == null || durationMs <= 0) return;
    final int targetMs = (durationMs * fraction.clamp(0.0, 1.0)).round();
    _recordVideoJumpDeparture(targetMs, source: JumpSource.progressBar);
    await controller.seekMs(targetMs);
  }

  /// 跳上/下一句并唤醒控制条（底部胶囊条「上/下一句」按钮，BUG-175 ②）。
  /// [forward] true=下一句、false=上一句。
  Future<void> _skipCueAndPokeControls({required bool forward}) async {
    _pokeControlsVisible();
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    // 有字幕时恒跳到相邻上/下一句（不因上一句太远退化成时间 seek，BUG-942）。
    // 无字幕/转场段：下一句前进 seekSeconds 秒(TODO-073)、上一句对称回退 seekSeconds
    // 秒(TODO-119，BUG-198)，两侧都不再在没字幕时 no-op 卡住。
    await (forward
        ? controller.skipToNextCueOrSeekForward(
            seekSeconds: _asbConfig.seekSeconds,
          )
        : controller.skipToPrevCueOrSeekBack(
            seekSeconds: _asbConfig.seekSeconds,
          ));
  }

  /// 全局悬浮球（docs/specs/2026-09-28-floating-ball.md）的视频场景按钮：播放 /
  /// 暂停、上 / 下一句、收藏当前句、截图。执行体与底栏同名按钮同一条
  /// （[_activateVideoControlItem] 的对应分支 / [_toggleFavoriteCurrentCue]），
  /// 只是不唤起控制条——球存在的意义就是控制条不在时也能操作。
  ///
  /// 小窗（桌面无边框小窗 / Android 画中画）与沉浸锁定时藏球：前者窗口里放不下、
  /// 系统画中画更不该叠应用内浮层；后者锁定本就屏蔽指针控制。
  ///
  /// 键是 [kVideoFloatingBallButtons] 里的 id；显示哪几颗由 设置 → 悬浮球 → 视频
  /// 决定。应用内悬浮球关闭时宿主不渲染，这里无条件挂载也无副作用。
  ///
  /// 全屏是推到根导航器上的独立路由（[_pushNeutralizedVideoFullscreen]），窗口侧
  /// 这份登记随之不再是「当前路由」，宿主会退回「其它页面」那组按钮——所以全屏
  /// 路由里要再挂一份（[child] 包住全屏内容），两份登记同源同按钮。
  /// 悬浮球「AI」取的当前页面上下文（视频页）；每次点球时现取。
  Map<String, Object?> _videoAiContext() {
    final int ms = _controller?.positionMs ?? 0;
    final Duration d = Duration(milliseconds: ms < 0 ? 0 : ms);
    String two(int n) => n.toString().padLeft(2, '0');
    final String mmss = '${two(d.inMinutes)}:${two(d.inSeconds % 60)}';
    final String work = (_playlistTitle ?? '').trim();
    final String ep = (_title ?? '').trim();
    final String title = work.isEmpty || work == ep
        ? ep
        : (ep.isEmpty ? work : '$work - $ep');
    return <String, Object?>{
      'itemKind': 'episode',
      'itemId': _activeBookUid,
      'itemTitle': title,
      'position': mmss,
      if (_isPlaylist && !_liveChannel) 'episode': _currentEpisode + 1,
    };
  }

  Widget _buildVideoFloatingBallScene(
    VideoPlayerController? controller, {
    Widget child = const SizedBox.shrink(),
  }) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable?>[
        controller,
        _miniSurface,
        _immersiveLocked,
      ]),
      child: child,
      builder: (BuildContext _, Widget? child) {
        final bool hideBall = _inMiniWindow || _immersiveLocked.value;
        if (controller == null) {
          return FloatingBallScene(
            scope: FloatingBallScope.video,
            aiContext: _videoAiContext,
            actions: const <String, ReaderHeaderAction>{},
            hideBall: hideBall,
            child: child!,
          );
        }
        final bool playing = controller.isPlaying;
        return FloatingBallScene(
          scope: FloatingBallScope.video,
          aiContext: _videoAiContext,
          hideBall: hideBall,
          actions: <String, ReaderHeaderAction>{
            'play_pause': ReaderHeaderAction(
              key: const ValueKey<String>('video_floating_ball_play_pause'),
              icon: playing ? Icons.pause : Icons.play_arrow,
              label: t.video_control_play_pause,
              onPressed: () => unawaited(controller.playOrPause()),
            ),
            'prev_cue': ReaderHeaderAction(
              key: const ValueKey<String>('video_floating_ball_prev_cue'),
              icon: Icons.skip_previous,
              label: t.video_control_previous_cue,
              onPressed: () => unawaited(
                controller.skipToPrevCueOrSeekBack(
                  seekSeconds: _asbConfig.seekSeconds,
                ),
              ),
            ),
            'next_cue': ReaderHeaderAction(
              key: const ValueKey<String>('video_floating_ball_next_cue'),
              icon: Icons.skip_next,
              label: t.video_control_next_cue,
              onPressed: () => unawaited(
                controller.skipToNextCueOrSeekForward(
                  seekSeconds: _asbConfig.seekSeconds,
                ),
              ),
            ),
            'favorite': ReaderHeaderAction(
              key: const ValueKey<String>('video_floating_ball_favorite'),
              icon: Icons.star_border,
              label: t.shortcut_action_video_toggle_favorite_sentence,
              onPressed: () => unawaited(_toggleFavoriteCurrentCue()),
            ),
            'screenshot': ReaderHeaderAction(
              key: const ValueKey<String>('video_floating_ball_screenshot'),
              icon: Icons.photo_camera_outlined,
              label: t.video_control_screenshot,
              onPressed: () => unawaited(_saveScreenshot()),
            ),
          },
          child: child!,
        );
      },
    );
  }

  AudioCue? _currentCueForAction() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return null;
    return controller.currentCue ??
        resolveMiningCueForPosition(
          cues: controller.cues,
          positionMs: controller.subtitleClockMs?.sinkMs ?? 0,
          delayMs: _delayMs,
        );
  }

  Future<void> _toggleFavoriteCurrentCue() async {
    final AudioCue? cue = _currentCueForAction();
    if (cue == null || cue.text.trim().isEmpty) {
      _showOsd(t.no_sentence_selected, severity: ToastSeverity.error);
      return;
    }
    // BUG-931：收藏不再唤起 media_kit 控制条——原先那句 poke 会派发合成 hover 把底栏
    // 进度条弹出来（用户报「碍眼」）。收藏结果走左上角 OSD 即可，无需显现控制条。
    // BUG-2030 之后这已不是收藏一处的特例：所有键盘 / 手柄入口（跳句 / seek / 跳章 /
    // 重播）都改走 [_keepControlsAliveIfVisible]，隐藏态一律不唤起；收藏这处更进一步，
    // 连续命都不需要（它压根不动播放位置）。
    await _toggleFavoriteCueForVideo(cue);
  }

  /// 「循环当前句」开 / 关（Ix4j5SKUth）。状态归 [VideoPlayerController.loopCurrentCue]，
  /// 开着时画面上常驻 [VideoLoopCueBadge]（[_buildLoopCueBadgeOverlay]）。没有字幕时
  /// 不开（开了也无句可循环），给出提示。
  void _toggleLoopCurrentCue() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final bool next = !controller.loopCurrentCue;
    if (next && controller.cues.isEmpty) {
      _showOsd(t.no_sentence_selected, severity: ToastSeverity.error);
      return;
    }
    controller.setLoopCurrentCue(next);
  }

  /// 重播当前句并在句尾暂停（副屏 S6）。没有字幕时给出与循环当前句相同的提示。
  void _replayCurrentCueThenPause() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (controller.cues.isEmpty) {
      _showOsd(t.no_sentence_selected, severity: ToastSeverity.error);
      return;
    }
    _keepControlsAliveIfVisible();
    unawaited(controller.replayCurrentCueThenPause());
  }

  /// 开 / 关「每句播完自动暂停」（副屏 S6），OSD 报新状态。
  void _toggleAutoPauseAtCueEnd() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final bool next = !controller.autoPauseAtCueEnd;
    controller.setAutoPauseAtCueEnd(next);
    _showOsd(
      next
          ? t.video_line_study_auto_pause_on
          : t.video_line_study_auto_pause_off,
      icon: FushiIcons.pauseCircle,
    );
  }

  /// A-B 循环三态切换（副屏 S6），OSD 报切换后的状态。B 不晚于 A 时控制器忽略，
  /// 不报。
  void _toggleAbLoop() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (!controller.toggleAbLoop()) return;
    final String message = controller.abLoopActive
        ? t.video_line_study_ab_on
        : controller.abLoopA != null
        ? t.video_line_study_ab_a_set
        : t.video_line_study_ab_cleared;
    _showOsd(message, icon: FushiIcons.repeatOne);
  }

  /// 重播当前句：回到本句开头**并起播**（Dbd86l4kA-：暂停态按重播也开始播放；
  /// 只跳不播的是「上 / 下一句字幕」）。
  Future<void> _replayCurrentCueAndKeepControls() async {
    final AudioCue? cue = _currentCueForAction();
    if (cue == null) return;
    _keepControlsAliveIfVisible();
    await _controller?.playFromCue(cue);
  }

  /// 重播上一句（TODO-378，BUG-287）：跳到上一条 cue 起点并播放，**不**退化成回退几秒
  /// （定位判据与底栏「上一句」按钮的 [VideoPlayerController.skipToPrevCue] 相同，
  /// 区别只在本动作一定起播，Dbd86l4kA-）。
  Future<void> _replayPreviousCueAndKeepControls() async {
    _keepControlsAliveIfVisible();
    await _controller?.playFromPreviousCue();
  }

  /// 弹快捷倍速浮层（TODO-438）：有按钮触发源时锚定 speed 按钮、按其槽位自适应方向
  /// （TODO-560：[sourceSlot] 决定上/下/左/右弹），复用 [_speedMenuPresets] 与
  /// [_setSpeed]。右键菜单没有稳定按钮锚点，退回可见 side panel，避免打开
  /// showWhenUnlinked=false 的不可见 follower。
  void _showSpeedMenu({LayerLink? popoverLink, VideoControlSlot? sourceSlot}) {
    if (popoverLink == null) {
      _showVideoSidePanel(_VideoSidePanelKind.speed);
      return;
    }
    _toggleControlPopover(
      _VideoControlPopoverKind.speed,
      popoverLink: popoverLink,
      sourceSlot: sourceSlot,
      sourceItem: VideoControlItem.speed,
    );
  }

  List<double> _speedMenuPresets() {
    final Set<double> values = <double>{};
    for (double speed = 0.5; speed <= 2.0001; speed += _speedStep) {
      values.add(double.parse(speed.toStringAsFixed(2)));
    }
    values.add(1.0);
    return values.toList()..sort();
  }

  Widget _buildSpeedSidePanel() {
    final List<double> speedPresets = _speedMenuPresets();
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: speedPresets.length,
      itemBuilder: (BuildContext ctx, int i) {
        final double speed = speedPresets[i];
        final bool selected = (speed - _playbackSpeed).abs() < 0.001;
        // 勾读侧板内部主题（M3E 下是中性深色方案的 primary），不读页面主题——
        // 浅色主题的 cs.primary 压在深色面板上发暗。
        final ColorScheme cs = Theme.of(ctx).colorScheme;
        return FushiListTileControl(
          dense: true,
          title: Text('${speed}x'),
          trailing: selected
              ? FushiIcon(FushiIcons.check, color: cs.primary)
              : null,
          onTap: () => unawaited(_setSpeed(speed)),
        );
      },
    );
  }

  /// 弹视频播放设置面板（阶段 B：schema 投影版）：面板行全部来自
  /// settings_schema_video.dart 的单一声明，本方法只构造 [VideoQuickSettingsHost]
  /// 能力槽——把页面权威值 getter 与既有回调（[_setDelayMs] / [_setSpeed] /
  /// [_persistSubtitleStyle] 等，均即时生效 + 持久化 + 实时预览）接进去。关闭后把
  /// 键盘焦点还给 Video（覆盖层夺焦后不会自动归还），恢复空格等快捷键。
  Widget _buildVideoQuickSettingsSheet({
    List<settings_dest.VideoGroup> groups =
        VideoQuickSettingsSheet.settingsGroups,
  }) {
    // 网页档：mpv / 弹幕都作用在 libmpv 或本地文件上，站点视频用不上；「画质增强」页签
    // 画成网页档的档位二选一 + 本档超分（拍板 cbKi3PN0G7-r2）。
    groups = _driver.settingsGroups(groups);
    return VideoQuickSettingsSheet(
      ref: ref,
      webPlaybackMode: _driver.playbackModeHost,
      // 单分组面板（字幕 / 音频）恒开在自己的分组；字幕面板挂载即触发字幕源加载。
      initialCategory: groups.length == 1
          ? groups.single.name
          : _settingsInitialCategory,
      groups: groups,
      host: _buildVideoQuickSettingsHost(),
    );
  }

  /// 播放页能力槽：schema 投影的视频项经它读页面状态 / 走页面回调实时应用。
  VideoQuickSettingsHost _buildVideoQuickSettingsHost() {
    return VideoQuickSettingsHost(
      uiScale: _videoUiScale,
      isTouchControls: !_isDesktopVideoControls,
      delayMs: () => _delayMs,
      speed: () => _playbackSpeed,
      subtitleStyle: () => _subtitleStyle,
      danmakuStyle: () => _danmakuController.style,
      controlLayout: () => _controlLayout,
      customActionBindings: () => _customActionBindings,
      onCustomActionBindingsChanged: _setVideoCustomActionBindings,
      onSetDelay: _setDelayMs,
      // TODO-2837：副字幕独立调轴（null = 跟随主字幕）。行只在副字幕轨激活
      // （secondaryCues 非空）时显示——hasSecondarySubtitle 是活值 getter，
      // 面板内切换副字幕轨后经 controller 通知即时显隐。
      secondaryDelayMs: () => _secondaryDelayMs,
      onSetSecondaryDelay: _setSecondaryDelayMs,
      hasSecondarySubtitle: () =>
          _controller?.secondaryCues.isNotEmpty ?? false,
      // TODO-701 阶段1：仅当当前有字幕 cue + 有对轴音源（本地视频路径，或互联 host
      // 能裁整集音轨）时给自动对轴按钮，否则置 null 让面板不显示该按钮。
      onAutoAlign:
          (_controller?.cues.isNotEmpty ?? false) &&
              _canResolveSubtitleAlignAudio
          ? _autoAlignSubtitle
          : null,
      // 「上/下一句对齐到当前时间」按钮：与键盘 Ctrl+Shift+←/→ 同一执行体。只要有
      // 字幕 cue 就能对齐（纯按 cue 时间轴求偏移，**不需要**视频本地路径 / 音频探测，
      // 故门条件比自动对轴松一档）；无 cue 时置 null 让面板不显示按钮。
      onSnapDelayToCue: (_controller?.cues.isNotEmpty ?? false)
          ? _snapSubtitleDelayToCue
          : null,
      // TODO-1051 阶段B：字幕对轴波形面板输入。有 cue + 对轴音源时给波形抽取回调
      // （否则 null，面板不显示）；面板拖动预览、松手才经 onSetDelay(_setDelayMs) 落盘。
      subtitleWaveformCues: _controller?.cues ?? const <AudioCue>[],
      videoDurationMs: _controller?.durationMs ?? 0,
      loadSubtitleWaveform:
          (_controller?.cues.isNotEmpty ?? false) &&
              _canResolveSubtitleAlignAudio
          ? _loadSubtitleWaveformSegment
          : null,
      subtitlePositionListenable: _controller,
      currentSubtitlePositionMs: () =>
          _controller?.subtitleClockMs?.sinkMs ?? -1,
      // TODO-1244：波形对轴视图逐句试听——seek 到该句时间并播放，复用现有播放器（不新建栈）。
      onPlaySubtitleCue: (int startMs) async {
        final VideoPlayerController? controller = _controller;
        if (controller == null) return;
        await controller.seekMs(startMs);
        await controller.play();
      },
      // 波形对轴视图内的播放/暂停按钮：读实时播放态 + 切换，复用现有播放器（不新建栈）。
      subtitleIsPlaying: () => _controller?.isPlaying ?? false,
      onToggleSubtitlePlayPause: () async {
        await _controller?.togglePlayPause();
      },
      // 波形对轴弹窗内的键盘快捷键：复用视频页 registry 驱动的整表（尊重用户重映射），
      // 让空格暂停 / 方向键 seek / `,``.` 帧步进等在弹窗打开时照常生效。排除会破坏弹窗
      // 自身的动作（Escape 关弹窗 / 全屏 / 打开字幕列表 / 沉浸锁）。
      subtitleAlignShortcuts: _controller == null
          ? null
          : buildVideoPlayerShortcutsFromRegistry(
              appModel.shortcutRegistry,
              _buildVideoShortcutActions(_controller!),
              exclude: const <ShortcutAction>{
                ShortcutAction.globalBack,
                ShortcutAction.videoToggleFullscreen,
                // BUG-2462：F11 也是视频全屏了，同样不在弹窗里切路由。
                ShortcutAction.globalToggleFullscreen,
                ShortcutAction.videoToggleSubtitleList,
                ShortcutAction.videoToggleImmersiveLock,
                // 对轴弹窗内再按「打开对轴」不叠第二层弹窗（与键盘直达路径一致）。
                ShortcutAction.videoOpenSubtitleAlign,
              },
            ),
      // 点击字幕波形把播放头跳过去（seek 到该 x 对应的时间，不强制播放，保留当前播放态）。
      onSeekSubtitleWaveform: (int ms) async {
        await _controller?.seekMs(ms);
      },
      onPreviewSpeed: (double v) => _setSpeed(v, persist: false),
      onSetSpeed: _setSpeed,
      onSetSubtitleObscureMode: _setSubtitleObscureMode,
      onSetSecondarySubtitleObscureMode: _setSecondarySubtitleObscureMode,
      onAsbConfigChanged: _setAsbConfig,
      // video-36f：只改 notifier，字幕 overlay 自己订阅重建，不 setState 整页。
      onSubtitleStylePreview: (VideoSubtitleStyle s) {
        if (mounted) _subtitleStyle = s;
      },
      onSubtitleStyleCommit: _persistSubtitleStyle,
      // TODO-2838：进入「拖拽调整字幕位置」模式（关设置侧栏 + 开拖拽，见 layout.part）。
      onEnterSubtitleDragAdjust: _enterSubtitleDragAdjust,
      // 浮条调轴：关设置侧栏 + 画面顶部挂调轴浮条（见 layout.part）。
      onEnterSubtitleDelayBar: _enterSubtitleDelayBar,
      // 字幕遮布：关设置侧栏 + 画面上挂可拖动 / 缩放的遮布框（见 layout.part）。
      onEnterSubtitleMaskEdit: _enterSubtitleMaskEdit,
      // TODO-1105：尊重 .ass 自带样式切换回调（持久化 + 重建让 overlay 即时生效）。
      onSubtitleObscureRevealChanged: _setVideoSubtitleObscureReveal,
      onSecondarySubtitleObscureRevealChanged:
          _setVideoSecondarySubtitleObscureReveal,
      onRespectAssStyleChanged: _setVideoRespectAssStyle,
      // 着色器/mpv 配置面板内嵌（不弹独立对话框）：这里只落偏好，下发由偏好监听统一做
      // （[_syncPlayerRenderPrefs]），等它做完再返回。
      onApplyShaders: (List<String> enabledNames) async {
        await appModel.prefsRepo.setVideoShadersEnabled(
          encodeEnabledShaders(enabledNames),
        );
        await _playerRenderPrefsSync;
      },
      onMpvConfigChanged: (VideoMpvConfig cfg) async {
        await appModel.prefsRepo.setVideoMpvConfig(VideoMpvConfig.encode(cfg));
        await _playerRenderPrefsSync;
      },
      // 导入 Lua 脚本后把目录即时装载进活播放器（幂等，已装载路径跳过）。删除不可
      // 卸载（mpv 无 unload-script），下次进入生效。
      onLuaScriptsChanged: () async {
        await _controller?.applyLuaScripts(await listLuaScriptPaths());
      },
      luaScriptStates: _controller?.luaScriptStates,
      onLockWindowAspectRatioChanged: _setLockWindowAspectRatio,
      onVideoFitModeChanged: _setVideoFitMode,
      onHdrOutputModeChanged: _setVideoHdrOutputMode,
      onYoutubeQualityChanged: _setYoutubeQualityTargetHeight,
      onImmersiveModeChanged: appModel.prefsRepo.setVideoImmersiveMode,
      onDanmakuEnabledChanged: _setVideoDanmakuEnabled,
      onDanmakuOnlineEnabledChanged: _setVideoDanmakuOnlineEnabled,
      onDanmakuMaxActiveChanged: _setVideoDanmakuMaxActive,
      // TODO-1376：弹幕样式（拖动即时预览，松手落盘）+ 屏蔽词/正则过滤 + 手动匹配入口。
      onDanmakuStylePreview: _previewVideoDanmakuStyle,
      onDanmakuStyleCommit: _setVideoDanmakuStyle,
      onDanmakuBlockRulesChanged: _setVideoDanmakuBlockRules,
      onManualDanmakuMatch: _openDanmakuManualMatch,
      // 「从本机 mpv 导入」找不到时用户手动指定的 mpv 目录，记住下次优先扫。
      onMpvShaderDirChanged: (String dir) =>
          appModel.prefsRepo.setVideoMpvShaderDir(dir),
      // 一键画质档位：原子落「mpv 内置缩放开关 + 启用集」并实时应用（着色器文件由
      // 着色器视图在回调前已下载到目录）。统一在此一处写两套 pref，消除两回调顺序耦合。
      onSelectShaderTier:
          (VideoShaderTier tier, bool highQuality, List<String> enabledNames) =>
              _applyShaderTier(highQuality, enabledNames),
      onControlLayoutChanged: _setVideoControlLayout,
      immersiveControlLayout: () => _immersiveControlLayout,
      onImmersiveControlLayoutChanged: _setVideoImmersiveControlLayout,
      // TODO-1158 / TODO-1159：多档画质入口（跨平台，经设置面板「播放」分类可达）。HLS
      // master variant 或 YouTube 流（懒解析多档）时给入口；点开画质侧栏（替换设置侧栏）。
      qualityOptionCount: _qualityOptionCount,
      qualityCurrentLabel: _qualityCurrentLabel,
      onOpenQuality: _hasQualityMenu ? _showQualityMenu : null,
      qualityMenu: _hasQualityMenu ? _qualityMenu : null,
      onSelectQuality: _hasQualityMenu ? _selectQualityChoice : null,
      // TODO-1351：轨切换收进设置面板对应 tab（音频轨在「音频」、字幕轨在「字幕」顶部），
      // 由页面构建内容（复用既有切轨/切源方法与数据），删掉外面浮的轨切换侧栏。
      audioTrackSection: _controller != null
          ? _buildAudioTrackSettingsSection(_controller!)
          : null,
      subtitleTrackSection: _controller != null
          ? _buildSubtitleTrackSettingsSection(_controller!)
          : null,
      // TODO-1350（字幕轨即时加载）：进入「字幕」分类时（重新）枚举当前视频字幕源，让
      // 字幕轨列表在打开分类那一刻就加载，不再依赖「字幕轨」按钮预填 / 关掉重开。
      onSubtitleCategoryShown: _ensureSubtitleMenuSourcesLoaded,
      // 主题不再在视频设置里单列：主题属于全局「外观」设置，视频画面自动继承 app 主题
      // （含自定义主题），无需在此重复暴露「视频主题」。
    );
  }

  void _showPlayerSettings({
    VideoControlSlot? sourceSlot,
    String? initialCategory,
    bool expandSecondarySubtitles = false,
  }) {
    // TODO-1351：记住目标分类（音频轨/字幕轨按钮传 'audio'/'subtitle'，设置按钮传 null），
    // 供 _buildVideoQuickSettingsSheet 读；面板 didUpdateWidget 据其变化跳分类。
    // 字幕 / 音频已是独立面板：这两个分类直接开对应面板，其余开设置面板并定位。
    final _VideoSidePanelKind kind = switch (initialCategory) {
      'subtitle' => _VideoSidePanelKind.subtitle,
      'audio' => _VideoSidePanelKind.audio,
      _ => _VideoSidePanelKind.settings,
    };
    _settingsInitialCategory = initialCategory;
    _expandSecondarySubtitlesOnOpen = expandSecondarySubtitles;
    _showVideoSidePanel(kind, sourceSlot: sourceSlot);
  }

  /// 把用户挑选/拖入的外部字幕文件 [srcPath] 拷到持久化
  /// `<appDocs>/video_subtitles/`（与 Jimaku 下载同目录），构造外挂
  /// [SubtitleSource] 后经 [_selectSubtitleSource] 应用（复用 cue 解析/切换/
  /// 持久化/失败提示全链路）。
  ///
  /// 拷贝到持久目录而非直接用原路径：原文件可能在临时/缓存区或后续被移动，落盘后
  /// 持久化的 `subtitleSource` 路径才稳定可恢复。格式不支持或拷贝失败时弹提示、
  /// 不切换。发布规则统一在 [importVideoSubtitleCopy]（BUG-6069 / BUG-6314）：落点是
  /// `video_subtitles/<集键>/<basename>`，同一集同名再导入原位替换，不同视频、不同集、
  /// 主副字幕互不覆盖；源路径已在受管目录内（生成 / 重定时 / OCR 的产物）时只解析绑定、不另发布副本。
  /// 正在导入中的源路径（去重防护）。窗口模式下页级 + controls 内层两个拖放目标
  /// 可能对同一次拖放都触发 onDrop（BUG-133）；同一 srcPath 在途时忽略二次调用，
  /// 避免重复拷贝 / 重复弹加载遮罩 / 重复 SnackBar。
  final Set<String> _subtitleImportsInFlight = <String>{};

  void _handlePlaybackDrop(
    VideoPlayerController controller,
    List<String> paths,
  ) {
    final DroppedFiles files = classifyDroppedFiles(paths);
    debugPrint(
      '[fushi-drop] [video-playback] classified '
      'subtitles=${files.subtitles.length} audios=${files.audios.length} '
      'pureAudios=${files.pureAudios.length} '
      'videos=${files.videos.length} books=${files.books.length} '
      'dictionaries=${files.dictionaries.length} unknown=${files.unknown.length}',
    );
    final String? sub = firstSubtitlePath(paths);
    final PlaybackDropIntent intent = decidePlaybackDropIntent(
      files: files,
      hasImportableSubtitle: sub != null,
    );
    debugPrint('[fushi-drop] [video-playback] intent=${intent.name}');
    switch (intent) {
      case PlaybackDropIntent.importSubtitle:
        unawaited(_importExternalSubtitle(controller, sub!));
      case PlaybackDropIntent.unsupportedSubtitle:
        _showOsd(
          t.video_subtitle_import_unsupported,
          severity: ToastSeverity.error,
        );
      case PlaybackDropIntent.unsupportedAudio:
        _showOsd(t.video_drop_audio_unsupported, severity: ToastSeverity.error);
      case PlaybackDropIntent.unsupportedSurface:
        _showOsd(t.video_drop_subtitle_only, severity: ToastSeverity.error);
      case PlaybackDropIntent.ignore:
        break;
    }
  }

  /// 字幕抽取/解析当前是否在进行。状态显示在右侧半透明字幕源面板里，画面仍可见；
  /// 底层 ffmpeg/文件解析 Future 目前没有取消契约，关闭面板只是不再打断观看。
  bool _subtitleLoadingShown = false;

  /// 本地视频内封文本轨正在后台读取完整字幕（整轨抽取，慢盘上一分钟以上）时的状态，
  /// 主 / 副字幕各一份。它**不锁**字幕菜单（区别于 [_subtitleLoadingShown]）：抽取期间
  /// 主字幕已由播放器解码顶着显示，用户可以随时取消读取、改选别的轨 / 关字幕 / 选外挂，
  /// 见 `subtitle.part.dart` 的 [_EmbeddedTextFullLoad]。
  _EmbeddedTextFullLoad? _primaryEmbeddedFullLoad;
  _EmbeddedTextFullLoad? _secondaryEmbeddedFullLoad;

  /// 正在把图形字幕轨整轨 OCR 成文字字幕（一次只跑一轨）。
  bool _graphicSubtitleOcrRunning = false;

  /// 整轨转文字的进度卡状态（null = 没在跑）。ValueNotifier：进度高频变化只重建卡片，
  /// 不重建整页。
  final ValueNotifier<GraphicSubtitleOcrJobState?> _graphicSubtitleOcrJob =
      ValueNotifier<GraphicSubtitleOcrJobState?>(null);

  /// 整轨转文字的取消信号（进度卡的 ✕）；没在跑为 null。
  Completer<void>? _graphicSubtitleOcrCancel;

  @override
  Widget build(BuildContext context) {
    final VideoPlayerController? controller = _controller;
    final VideoController? videoController = controller?.videoController;
    final ColorScheme cs = Theme.of(context).colorScheme;
    // 视频页是**窗口全屏的合法宿主**之一：全屏键（默认 F11）只在小说 / 漫画 / 视频
    // 里能进入全屏，靠的就是这层声明（见 [WindowFullscreenHosts]）。它零布局、零行为，
    // 只在挂载期间登记自己所在的路由。
    //
    // TODO-1342：最外层包一层手柄输入层，让桌面轮询的 [GamepadButtonIntent] 与
    // Android 原生手柄按键都能落到本页的视频动作（play/pause、seek、音量、字幕、全屏、
    // 返回）。放在 [PopScope] 之上 ⇒ 是 [_videoFocusNode] 及所有子焦点节点的祖先，
    // 冒泡/派发都能命中；wrapper 自身不夺焦（见 [_wrapVideoGamepadControls]）。
    return WindowFullscreenHost(
      child: _wrapVideoGamepadControls(
        PopScope(
          // 始终 `canPop: false` 自管退出：① 浮层栈非空时 back 先关栈（一层一层退），
          // 浮层在根 Overlay 退出视频路由不会自动清它，必须在 pop 前拦截；② 栈空真退出
          // 时，先**同步发起** `flushPosition()` 把退出瞬间位置排进 drift 队列，再手动
          // pop（BUG-2119：不 await——退出不能被落库成败绑架；写请求一旦发出就在后台
          // 完成，不随 State 销毁消失，后续页面对同一行的读排在它之后）。
          canPop: false,
          onPopInvokedWithResult: (bool didPop, Object? _) async {
            if (didPop) return;
            await _handleBackOrExit();
          },
          // 桌面自绘顶栏挂在 Navigator 外只认根主题 surface；窗口化播放时页面
          // 最顶上是黑底画面（Video fill 黑 + 上下黑边），不上报就在画面顶上
          // 压一条浅色带。零布局。
          child: FushiTitleBarColorScope(
            colors: _desktopTitleBarColors(controller, videoController, cs),
            // 控制条浮出时沉浸标题行一起浮出：窗口按钮与拖动区随控制条出现，
            // 不必先摸到窗口顶边停留（反馈 BEX2_5K1zV「播放器里窗口拖不动」，
            // BUG-3929）。用控制条真实可见态，不用字幕避让那份门控派生值。
            // 控制条显隐不重建本页，只重建这一层表态（child 预先建好）。
            child: ValueListenableBuilder<bool>(
              valueListenable: _mediaKitControlsVisible,
              builder: (BuildContext context, bool visible, Widget? page) =>
                  FushiTitleBarRevealScope(revealed: visible, child: page!),
              child: _wrapDiscLaunchTransition(
                _buildScaffold(controller, videoController, cs),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 桌面自绘顶栏该跟的颜色＝本页最顶上一排像素：回看横幅在场时是横幅底，
  /// 画面已挂上时是播放器黑底，加载 / 失败 / 缺资源态就是页面 surface（不表态，
  /// 顶栏用根主题）。
  FushiTitleBarColors? _desktopTitleBarColors(
    VideoPlayerController? controller,
    VideoController? videoController,
    ColorScheme cs,
  ) {
    if (_sourceReviewSession case final SourceReviewSession session
        when session.isReview) {
      return (
        background: cs.secondaryContainer,
        foreground: cs.onSecondaryContainer,
      );
    }
    // 网页档（站点页面）：顶栏实色、页面从顶栏下沿开始——工具条不能被窗口按钮压住。
    if (_driver.showsSitePage) {
      return fushiTitleBarColorsOn(cs.surface);
    }
    final bool videoShown =
        !_failed &&
        !_missingResource &&
        controller != null &&
        videoController != null &&
        _videoReadyToShow &&
        // 网页档没视频时顶上是站点页面自己（登录 / 选人），不是黑底画面。
        !_driver.showsSitePage;
    return videoShown ? fushiTitleBarColorsOn(Colors.black) : null;
  }

  Widget _buildScaffold(
    VideoPlayerController? controller,
    VideoController? videoController,
    ColorScheme cs,
  ) {
    // 不再用 Scaffold AppBar：媒体播放器自带「视频内顶栏」（media_kit controls 的
    // topButtonBar），外层再叠一条 AppBar 等于两条顶栏、互相重复（BUG-102）。改为
    // 把返回/标题/剧集导航全部并入视频内顶栏（见 [_desktopControlsTheme] /
    // [_mobileControlsTheme]），与播放控制一起随鼠标/触摸显隐，单一顶栏。
    // 横幅卸载后会话仍在：继续观看期间的制卡/覆写照样走 [SourceReviewSession]，
    // 它的失败提示只认最后一次 attach 的 context。横幅是唯一 attach 点时，继续观看
    // 那一帧起 context 就是已卸载的，提示会被静默吞掉——由页面自己接管。
    _sourceReviewSession?.attachContext(context);
    // video-36e：失败 / 缺失态的 controls 永远不建，等着进全屏的闸门在这里收到放弃事件
    // （帧后回调里退掉接管来的原生全屏）。
    if (_failed || _missingResource) _initialFullscreen.notify();
    final Widget body = _failed
        ? _buildFailedBody(cs)
        // TODO-897：本地资源缺失态——必须在转圈判据之前短路（缺失时不调 load，
        // _controller 维持 null 也会落进下面的 spinner 分支无限转圈）。
        : _missingResource
        ? _buildMissingResourceBody(cs)
        // TODO-1276：首开时把 `!_videoReadyToShow` 并入转圈判据——页级加载态
        // 保持到首帧真正解码出画再挂载 [Video]，杜绝与 media_kit 缓冲圈接力成
        // 「转两次圈」。换集 [_videoReadyToShow] 恒 true 不进此分支（行为不变）。
        : (controller == null || videoController == null || !_videoReadyToShow)
        ? _buildLoadingBody()
        // BUG-1864：裸空格覆盖不再挂这里——它已上提到窗口与全屏共用的
        // [_wrapVideoGamepadControls]（全屏是独立路由，不经过本 Scaffold）。
        : _pageDropTarget(
            controller,
            _buildVideoBody(controller, videoController),
          );
    return Scaffold(
      // 网页档（底层合成）：站点画面是垫在 Flutter 下面的 WebView2 子窗口，从透明像素处
      // 透出来——页底不能有任何不透明底色（加载 / 失败态自己垫底）。
      backgroundColor: _driver.videoShowsThroughPage
          ? Colors.transparent
          : cs.surface,
      body: Column(
        children: <Widget>[
          // 全局悬浮球的场景按钮（零尺寸，见 [_buildVideoFloatingBallScene]）。
          _buildVideoFloatingBallScene(controller),
          // 继续观看后这条栏必须整条消失：此刻已是普通观看，页面要和平时看视频
          // 完全一样，不能再留第二条常驻顶栏把画面挤下去（BUG-102 的单一顶栏原
          // 则）。要回卡片片段就重新点一次 Anki 里的来源链接，走完整回看链路。
          // 横幅自己带 SafeArea（让出状态栏与横屏刘海）；外面不能再套一层，否则
          // 横屏时刘海那一侧被外层让成横幅底色以外的空白条。
          if (_sourceReviewSession case final SourceReviewSession session
              when session.isReview)
            SourceReviewBanner(
              runHidden: runWithLookupPopupHidden,
              session: session,
              onReturn: () => unawaited(_handleBackOrExit()),
            ),
          Expanded(child: body),
        ],
      ),
    );
  }

  /// TODO-1213：有上下文加载态（替代裸 `CircularProgressIndicator`）。标题（让用户知道
  /// 在加载哪个视频）+ 顶部返回入口（加载中随时可退出、不卡死，走 [_handleBackOrExit]
  /// 与正常退出同路径）+ 阶段文案（连接流 / 下载字幕 / 缓冲 / 准备）+ 字幕下载确定性
  /// 进度。纯 UI，不碰 controller.load 时序。
  Widget _buildLoadingBody() {
    final String title =
        _titleNotifier.value ??
        _title ??
        _driver.sourceTitle ??
        _bookRow?.title ??
        '';
    return VideoLoadingOverlay(
      title: title,
      phaseText: _loadingPhaseLabel(_loadingPhase),
      progress: _loadingPhase == _VideoLoadPhase.downloadingSubtitle
          ? _subtitleProgress
          : null,
      // 首开在途时 [_controller] 仍是 null，速度采样挂在 [_pendingController] 上。
      readSpeed: _networkReadSpeedOf(_controller ?? _pendingController),
      onBack: () => unawaited(_handleBackOrExit()),
      actions: _liveChannelStepButtons(),
    );
  }

  /// 网络流才有读取速度可显（本地文件读盘的 `cache-speed` 没有意义）；controller
  /// 未建 / 非网络源恒 null，overlay 与缓冲圈据此不渲染速度行。
  ValueListenable<double?>? _networkReadSpeedOf(
    VideoPlayerController? controller,
  ) {
    if (controller == null || !controller.isNetworkSource) return null;
    return controller.networkReadBytesPerSecond;
  }

  /// TODO-1213：加载阶段 → 本地化文案。
  String _loadingPhaseLabel(_VideoLoadPhase phase) {
    switch (phase) {
      case _VideoLoadPhase.connecting:
        return t.video_loading_connecting;
      case _VideoLoadPhase.downloadingSubtitle:
        return t.video_loading_subtitle;
      case _VideoLoadPhase.buffering:
        return t.video_loading_buffering;
      case _VideoLoadPhase.preparing:
        return t.video_loading_preparing;
    }
  }

  /// TODO-897 / BUG-805：本地资源缺失态正文（不转圈）。中性图标 + 文案 + 「重新导入 /
  /// 删除条目（仅单视频）/ 返回」三个真按钮，对应 [_promptMissingResource] 的选项；首帧若
  /// 对话框被取消，用户仍能从这里再次触发。「重新导入」走 [_reimportMissingResource]
  /// 真动作（BUG-805 前是空操作 pop）。
  ///
  /// 「返回」是缺失态**唯一可见、可点**的出口，不可省（BUG-2229）：本页有意不挂
  /// AppBar（BUG-102，退出/标题/剧集导航全并进 media_kit controls 的视频内顶栏），
  /// 而缺失态根本没有 controller ⇒ 内顶栏不存在。于是鼠标用户在屏幕上找不到任何
  /// 退出入口——这正是用户报上来的那张截图。
  ///
  /// **但它不是唯一的退出路径**，别据此以为别的路在缺失态是断的（照那样理解会去
  /// 删掉真正在起作用的东西）：`PopScope` 挂在 [_buildScaffold] **之外**，所以
  /// Android 系统返回键一直通；键盘/手柄主通道里 `globalBack` 被**刻意**分流在
  /// `controller == null` 那道门之前（见本文件里那段注释），所以 Esc / Alt+← /
  /// 手柄 B 也一直通。这颗按钮补的是**可发现性**，不是可达性。
  /// 与失败态 [_buildFailedBody]、加载态 [_buildLoadingBody] 的退出走同一条
  /// [_handleBackOrExit]（同样会 flush 播放位置、清浮层栈）。
  Widget _buildMissingResourceBody(ColorScheme cs) {
    final VideoBookRow? row = _missingRow;
    final bool archived = _missingIsArchived;
    final bool canDelete =
        row != null && !archived && !_isPlaylist && _driver.offersLibraryRepair;
    final String title = _title ?? row?.title ?? '';
    return FloatingBallLane(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIcon(
                archived ? FushiIcons.bookmarks : Icons.video_file_outlined,
                color: archived ? cs.onSurfaceVariant : cs.error,
                size: 48,
              ),
              const SizedBox(height: 16),
              Text(
                archived
                    ? '$title\n\n${t.video_archive_play_disabled}'
                    : t.video_resource_missing_message(title: title),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  // 重新导入 = 主修复动作（真动作：单视频重链选文件 / 播放列表打开导入对话框）。
                  FushiFilledButton.tonal(
                    onPressed: () => unawaited(_reimportMissingResource(row)),
                    child: Text(t.video_resource_missing_reimport),
                  ),
                  if (canDelete)
                    FushiTextButton(
                      onPressed: () =>
                          unawaited(_confirmMissingResourceDelete(row)),
                      child: Text(t.dialog_delete),
                    ),
                  // BUG-2229：退出入口。缺失态没有视频内顶栏，这是唯一的出口。
                  FushiTextButton(
                    onPressed: () => unawaited(_handleBackOrExit()),
                    child: Text(t.back),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 把加载失败的异常映射成一句用户可读的原因文案。YouTube/网络流最常见的三类失败
  /// （解析/连接超时、网络错误、视频不可用/受限）各给出可指导的说明；无法归类时回退
  /// 通用文案。纯字符串判据（异常类型 + 消息关键词），best-effort、绝不抛。
  String _describeLoadFailure(Object? error) {
    // 来源已给出用户可读的原因（音乐插件 MV「需要会员」等）：原样显示。
    if (error is RemoteVideoStreamRefusedException) return error.message;
    if (error is TimeoutException) return t.video_load_failed_timeout;
    // YouTube 兜底链每个 client 都死在传输层（连不上 / 超时）：出口问题（没走代理、
    // DNS 被污染），不是视频不可用。消息里的「manifest failed」不能再被下面的子串
    // 判据当成「不可用」（Android 没接 Wi-Fi 代理时就是这样被误报的）。
    if (error is YoutubeManifestException && error.isTransportFailure) {
      return t.video_load_failed_network;
    }
    if (error is VideoDiscMenuException) {
      if (error.code == 'java-runtime-unavailable') {
        return t.video_disc_runtime_required;
      }
      if (error.code == kVideoDiscRemoteRuntimeUnsupported) {
        return t.video_disc_menu_unavailable_remote_runtime;
      }
      if (error.code == kVideoDiscRemoteDvdFolder) {
        return t.video_disc_menu_unavailable_remote_dvd_folder;
      }
      return error.code.startsWith('navigation-')
          ? t.video_disc_menu_unsupported
          : t.video_disc_navigation_failed;
    }
    if (error is UnsupportedError &&
        error.toString().toLowerCase().contains('disc')) {
      return t.video_disc_menu_unsupported;
    }
    if (error is AacsConfigurationException) {
      return switch (error.code) {
        AacsConfigurationError.networkFailure => t.video_bluray_config_network,
        AacsConfigurationError.unsupportedDisc =>
          t.video_bluray_protection_unsupported,
        AacsConfigurationError.discNotMatched => t.video_bluray_config_no_match,
        AacsConfigurationError.invalidConfiguration =>
          t.video_bluray_config_invalid,
        AacsConfigurationError.missingConfiguration =>
          t.video_bluray_config_missing,
      };
    }
    // 首个单元就解不开：数据坏了（全零 / 已被同一 key 解开过）直说是盘坏，只有无先例时
    // 才提 KEYDB——那时数据本身分不清 key 错还是首单元坏，文案两种都说。
    if (error is AacsUnitDecryptException) {
      final String name = error.streamName ?? '';
      final String offset = '${error.unitOffset}';
      return switch (error.failure) {
        AacsUnitFailure.corruptData => t.video_bluray_stream_corrupt(
          name: name,
          offset: offset,
        ),
        AacsUnitFailure.keyMismatchOrCorrupt =>
          t.video_bluray_stream_undecryptable(name: name, offset: offset),
      };
    }
    // AACS 加密的蓝光码流：原因确定，libmpv 那边只会给黑屏不给错误。
    if (error is BlurayEncryptedStreamException) {
      return t.video_bluray_stream_encrypted;
    }
    // `.strm` 流指针读不出可播地址：原因明确，不走下面的子串阶梯。
    if (error is StrmResolveException) {
      return switch (error.failure) {
        StrmResolveFailure.localTarget => t.video_strm_target_local,
        StrmResolveFailure.empty ||
        StrmResolveFailure.unsupportedTarget => t.video_strm_target_unsupported,
        StrmResolveFailure.unreadable => t.video_strm_file_unreadable,
      };
    }
    // Apple 上不放行 native 自握手的加密流协议（rtsps / rtmps / rtmpe）。
    if (error is UnsupportedStreamProtocolException) {
      return t.video_stream_protocol_unsupported_apple;
    }
    // BUG-1693：互联对端一台都探不到（对端未运行 Fushi / 离线）有类型可依，
    // 优先分派——它既不是「视频不可用」也不是「本机网络故障」。
    if (error is SyncPeerUnreachableError) return t.sync_err_peer_unreachable;
    // 云盘流播起播前的预读撞上登录失效（refresh token 过期 / 被吊销）：可操作项是
    // 重新登录，不是「视频不可用」。按类型分派，措辞与同步设置页同一套。
    if (error is SyncAuthError) {
      return friendlySyncAuthFailure(error.kind, error.serverReason);
    }
    // 视频源扩展明确回答「这一集没有可播的流」：既不是网络故障也不是站点拒绝，
    // 作品页已不再预解析拦这一层（点集直接进播放器），失败态得把原因说清。
    if (error is MihonRuntimeException && error.code == 'NO_VIDEOS') {
      return t.video_online_stream_none;
    }
    // 视频源给的是种子（磁链）：不是网络故障也不是流失效，本宿主不做种子流播——
    // 原因说清，失败页另给「用种子下载」入口（反馈 xAeextyOV1）。
    if (error is AnimeSourceTorrentVideoException) {
      return t.video_online_stream_torrent;
    }
    // 桥超时有自己的类型化证据，不该掉进下面的裸子串阶梯——它的消息里带「timed out」，
    // 会被网络判据先吃掉报成「网络错误，请检查网络连接」，把用户指向自己的网线。
    if (error is MihonRuntimeException && error.code == 'BRIDGE_TIMEOUT') {
      return t.video_load_failed_timeout;
    }
    final String s = error?.toString().toLowerCase() ?? '';
    // 网络判据先行（BUG-1693 顺带修）：旧序里 'age'/'unavailable' 排在前面且
    // 'age' 是裸子串——'message'/'package'/'storage' 这类传输错误文本都含 'age'，
    // 真网络故障会被误标成「视频不可用/受限」。'age' 加词界（age-restricted /
    // age_verification / " age "），并把可归因的网络关键词放到它之前。
    if (s.contains('socket') ||
        s.contains('network') ||
        s.contains('connection') ||
        s.contains('handshake') ||
        s.contains('failed host lookup') ||
        s.contains('timed out')) {
      return t.video_load_failed_network;
    }
    if (s.contains('403') ||
        s.contains('forbidden') ||
        s.contains('manifest failed') ||
        s.contains('unavailable') ||
        s.contains('unplayable') ||
        RegExp(r'\bage[ _-]').hasMatch(s) ||
        s.contains('private')) {
      return t.video_load_failed_unavailable;
    }
    return t.video_load_failed_generic;
  }

  /// BUG-2441：libmpv 层错误（`player.stream.error`）的归宿——**只留证，不判决**。
  ///
  /// 关键事实：`player.stream.error` **不是「媒体打不开」的专用通道**。media_kit 把
  /// mpv 里 level == error 且 prefix ∈ `{file, ffmpeg(tcp: 开头), vd, ad, cplayer,
  /// stream}` 的日志**全部**灌进这条流（`media_kit/lib/src/player/native/player/
  /// real.dart`），而这些在**完全正常**的播放里也会出现：hwdec 候选逐个试错会打
  /// `[vd] Could not open codec.`，外挂音轨 / 外挂字幕打不开会打
  /// `[cplayer] Can not open external file …` / `[stream] Failed to open …`。
  ///
  /// 所以拿它当失败判据是错的：`load()` 刚返回那一段时间里 [mediaOpened] 还没被观测
  /// 到翻真（media_kit 的 `open()` 先 `stop()` 把 state 清零，`loadfile` 只下发不等
  /// 解析完，重容器上这个窗口有一秒以上），上述任一条正常错误都会把**正在正常起播**
  /// 的页面打成失败页——而播放器并不会因此停下，音频还会在失败页背后继续响。
  ///
  /// 判决权因此收归唯一判据：「给足时间后媒体仍未打开」（见
  /// [_promoteVideoReadyOrDiagnose]）。本方法只做两件事：落日志留证、把最后一条错误
  /// 文本记下来，供那条判据在真判失败时附进诊断日志。唯一提前判的是直播频道自己的地址被
  /// 明说打不开、且媒体确实没打开（[_VideoLiveChannel._failFastIfLiveChannelRefused]）。
  void _handlePlaybackError(String message) {
    ErrorLogService.instance.log(
      'VideoFushi.playerError',
      message,
      StackTrace.current,
    );
    _lastPlaybackErrorMessage = message;
    _failFastIfLiveChannelRefused();
  }

  /// 加载失败态「重试」：清失败标记后从头重跑 [_init]（本地重读 row、流媒体重解析
  /// getManifest——临时流 URL 过期也会自愈）。与首次打开同一路径，覆盖所有失败点。
  void _retryLoad() {
    if (!mounted) return;
    setState(() {
      _failed = false;
      _failureHealsOnOpen = false;
      _failReason = null;
      _failTorrentVideo = null;
    });
    _setLoadingPhase(_VideoLoadPhase.connecting);
    unawaited(_init());
  }

  /// 把视频源给的种子交给下载管线：打开下载中心的「添加任务」框并预填磁链与标题
  /// （P2P 说明、本机 / 互联 host 落点、目标来源照常由用户确认，与手动粘贴同一路）。
  Future<void> _downloadTorrentVideo(
    AnimeSourceTorrentVideoException torrent,
  ) async {
    if (!StoreRestrictedCapability.downloads.isAvailable) return;
    await downloadsUiFeature.required.showManualTaskDialog(
      context: context,
      appModel: appModel,
      initialMagnet: torrent.magnetUri,
      initialTitle: torrent.title,
    );
  }

  /// 加载失败态正文（替代旧的「一个居中红叹号、无任何说明」）。图标 + 标题 + 具体
  /// 原因（[_failReason]，缺省回退通用文案）+ 「重试 / 返回」按钮，让用户知道为何失败、
  /// 能一键重试或退出，不再对着孤零零的叹号发懵。
  Widget _buildFailedBody(ColorScheme cs) {
    final String title =
        _titleNotifier.value ??
        _title ??
        _driver.sourceTitle ??
        _bookRow?.title ??
        '';
    final String reason = _failReason ?? t.video_load_failed_generic;
    final AnimeSourceTorrentVideoException? torrent = _failTorrentVideo;
    // 下载中心在 iOS 上整体缺席（判据只问 store_compliance.dart）：那边只说原因、不给入口。
    final bool offerTorrentDownload =
        torrent != null && StoreRestrictedCapability.downloads.isAvailable;
    return FloatingBallLane(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIcon(Icons.error_outline, color: cs.error, size: 48),
              const SizedBox(height: 16),
              Text(
                t.video_load_failed_title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (title.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                reason,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  if (torrent != null && offerTorrentDownload)
                    FushiFilledButton.icon(
                      onPressed: () =>
                          unawaited(_downloadTorrentVideo(torrent)),
                      icon: const FushiIcon(FushiIcons.download),
                      label: Text(t.video_online_stream_torrent_download),
                    ),
                  FushiFilledButton.tonalIcon(
                    onPressed: _retryLoad,
                    icon: const FushiIcon(Icons.refresh),
                    label: Text(t.video_load_failed_retry),
                  ),
                  ..._liveChannelStepButtons(),
                  FushiTextButton(
                    onPressed: () => unawaited(_handleBackOrExit()),
                    child: Text(t.video_load_failed_back),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 页级字幕拖放目标（BUG-133）。controls 内层也挂了一个（[_buildVideoControls]）供
  /// **全屏**用（media_kit 全屏是另推的根路由、复用同一 controls builder）；但窗口
  /// 模式下那个深埋在 media_kit `Video`→controls 子树里，实测 Windows OS 拖放在视频
  /// 区「完全没反应」。这里在页面顶层（与书架/视频库同款已验证可用的高层挂载点）再挂
  /// 一个，保证窗口模式可靠收到拖放；与内层重复触发由 [_importExternalSubtitle] 的
  /// 去重防护兜住。全屏时本页被全屏路由 Offstage、renderBox 尺寸归零 → 本目标不命中，
  /// 只剩内层生效，不会双触发。
  Widget _pageDropTarget(VideoPlayerController controller, Widget child) {
    return FushiFileDropTarget(
      debugLabel: 'video-playback-page',
      onDrop: (List<String> paths, Offset _) {
        _handlePlaybackDrop(controller, paths);
      },
      child: child,
    );
  }

  /// 按下侧的按钮号记账（BUG-2403）。与 [_handleVideoPointerUp] 挂在**同一个**
  /// [Listener] 上，命中集合逐字一致，所以每一次进得了抬起判定的按下都记得到账。
  ///
  /// 只记非主键：左键与触摸在 [domMouseButtonFromPointerButtons] 里恒折不出按钮号，
  /// 集合对它们始终为空，双击路径零改变。
  ///
  /// 同一处顺带记「按下是否落在控件上」（[_chromeVideoPointers]）：按真实 hit-test
  /// 判，取代旧的顶 / 底两条按钮行高几何带——M3E 浮动底栏比那条带高，连点 ±Ns
  /// 的上半截会被当成双击画面切全屏。
  void _recordVideoPointerButton(PointerDownEvent event) {
    if (domMouseButtonFromPointerButtons(event.buttons) != null) {
      _nonPrimaryVideoPointers.add(event.pointer);
    }
    if (videoPointerHitsChrome(
      globalPosition: event.position,
      viewId: event.viewId,
    )) {
      _chromeVideoPointers.add(event.pointer);
    }
  }

  /// 指针被系统取消（手势竞技场外的取消、设备移除…）时销账，否则该 pointer id 的记录
  /// 会一直留在集合里——抬起事件不会再来，[_handleVideoPointerUp] 也就没机会取走。
  void _forgetVideoPointerButton(PointerCancelEvent event) {
    _nonPrimaryVideoPointers.remove(event.pointer);
    _chromeVideoPointers.remove(event.pointer);
    _subtitleLookupPointers.remove(event.pointer);
    _subtitleTapPointers.remove(event.pointer);
  }

  void _handleVideoPointerUp(PointerUpEvent event) {
    if (_discLearningBlocked) return;
    // BUG-2403：这次抬起的是不是非主键。账在按下侧记（[_recordVideoPointerButton]），
    // 这里**一次性取走**——放在函数最前面，下面每条早返回都已经销过账，集合不会随
    // 点击次数增长。
    final bool nonPrimaryButton = _nonPrimaryVideoPointers.remove(
      event.pointer,
    );
    final bool chromePointer = _chromeVideoPointers.remove(event.pointer);
    final bool lookupPointer = _subtitleLookupPointers.remove(event.pointer);
    final bool subtitleTapPointer = _subtitleTapPointers.remove(event.pointer);
    // 点视频区任意位置 = 用户把交互意图交还播放器：顺手收回键盘焦点（TODO-040 ①
    // 「点了外面/焦点丢失后」的恢复路径——与原生播放器一致，点一下画面即恢复键盘）。
    // 查词浮层打开时点击被根 Overlay barrier 拦截、到不了这里，guard 仅兜底；点
    // 控制条按钮随后弹出的菜单/对话框会再夺焦，其 whenComplete 自会归还，不冲突。
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    // 触屏点画面唤回视频左侧锁 / 解锁按钮（TODO-126）。沉浸态下控制条指针被 gate，但本
    // 外层 Listener 在 gate 之外仍收到指针，故沉浸态点画面也能唤回解锁按钮（移动端无 hover）。
    _pokeLockButton();
    // BUG-2403：下面整段「双击画面」判定（桌面 → 切全屏 / 双击左右区 seek，移动 →
    // 暂停）此前完全不看按钮号，右键（中键 / 侧键同理）的两次抬起照样落进 400ms +
    // 48px 的窗口，于是桌面「右键双击画面」直接 [_toggleVideoFullscreen]，在全屏里就
    // 表现为「右键双击把全屏关掉」。挂载点的注释一直写着「左键双击全屏」
    // （[_buildVideoControlsInner] 的 Listener），只是那个判据从来没写进实现。
    //
    // 焦点归还与唤回锁按钮排在本门之前：那两件事的语义是「用户在画面上有动作」，与
    // 按了哪个键无关，右键弹菜单前照样该做（既有行为，不动）。
    //
    // 非主键不碰 [_lastVideoPointerUpAt]：它对左键的双击追踪是透明的，「左—右—左」
    // 仍是 400ms 内的两次左键 = 双击，与原生播放器一致。
    if (nonPrimaryButton) return;
    // 选集横轨打开时，视频区由 dismiss barrier 接管这次点击并只关闭横轨；外层
    // Listener 仍会先收到 pointer-up，必须在 barrier 的 onTap 执行前早返回，否则同一次
    // 点击还会进入双击 / 暂停 / 全屏判定（BUG-1501）。点横轨自身也会经过本 Listener，
    // 同样早返回才能保证选集卡片只执行换集、不误触播放器手势。
    if (_episodeListVisible.value) {
      _lastVideoPointerUpAt = null;
      _lastVideoPointerUpPosition = null;
      return;
    }
    // 侧栏（设置 / 字幕列表 / 音轨等）打开时，点面板本身不应被误判成「点画面」（BUG-246）：
    // 侧栏 overlay 是本 Stack 的子节点，但本外层 [Listener] 用 translucent 命中行为，仍会
    // 收到落在面板上的 pointer-up；若放行下方逻辑，连续两次点面板会被 400ms/48px 双击判据
    // 误判成「双击画面」→ 桌面触发 [_toggleVideoFullscreen]、移动触发暂停。这里对齐沉浸锁
    // 的早返回门控：任意侧栏开着时一律不参与控制条 toggle / 双击 / 暂停 / 全屏判定，并清掉
    // 双击追踪，避免关闭面板后残留时间戳被下一次真点画面误配成双击。
    if (_videoSidePanel.value != null) {
      _lastVideoPointerUpAt = null;
      _lastVideoPointerUpPosition = null;
      return;
    }
    // 按下落在控件上（控制条任意位置 / 任何可点浮层按钮）不是「点画面」：不参与双击
    // 判定，并清掉双击追踪——否则连点 ±Ns 这类按钮，两次抬起就凑成一次双击画面。
    final BuildContext? controlsContext = _videoControlsContext;
    if (controlsContext == null || !controlsContext.mounted || chromePointer) {
      _lastVideoPointerUpAt = null;
      _lastVideoPointerUpPosition = null;
      return;
    }

    // 归字幕查词的触摸（[_subtitleLookupPointers]）不参与双击画面判定，也清掉追踪：
    // 字外一击接字上一击同样不算双击画面。
    if (lookupPointer) {
      _lastVideoPointerUpAt = null;
      _lastVideoPointerUpPosition = null;
      return;
    }

    // 沉浸锁定 + 字幕遮蔽：点画面任意处显示 / 遮回当前句（不等双击窗口，立即生效；
    // full 档的双击 seek 照常往下走，首击顺带显形无害）。
    // 按在字上而单击不查词的触摸除外：等手势定下是单击再处理
    // （[_forwardSubtitleTapToControls]）。
    if (!subtitleTapPointer) {
      _maybeToggleImmersiveSubtitleReveal(event.position);
    }

    // 移动端点画面（非控制条按钮）的控制条显隐 toggle 不再在 Fushi 侧另做镜像
    // （TODO-364）：本外层 [Listener] 是 translucent，同一次点击会继续命中下方 media_kit
    // 移动控制条自己的手势层 → 其 `onTap` 翻 `visible` 并推送 [_mediaKitControlsVisible]，
    // 字幕避让由 [_applyControlsVisibilityFromMediaKit] 派生，与真实控制条同相位（旧实现在此
    // 用 Fushi 镜像独立 toggle，与 media_kit 各自计时 → 并发操作时方向反，是本 BUG 根因）。

    final DateTime now = DateTime.now();
    final DateTime? lastAt = _lastVideoPointerUpAt;
    final Offset? lastPosition = _lastVideoPointerUpPosition;
    _lastVideoPointerUpAt = now;
    _lastVideoPointerUpPosition = event.position;
    if (lastAt == null || lastPosition == null) return;
    if (now.difference(lastAt) > _videoDoubleClickInterval) return;
    if ((event.position - lastPosition).distance > _videoDoubleClickSlop) {
      return;
    }
    _lastVideoPointerUpAt = null;
    _lastVideoPointerUpPosition = null;
    if (_immersiveLocked.value && !_immersiveAllowsDoubleTapSeek) {
      return;
    }
    // TODO-173/BUG-231: 双击左/右区先尝试快进/快退（或跳上/下一句）。落在左 / 右
    // 区（且双击行为已开启）则在此早返回。未锁定或 full 模式下，中带
    // 落空继续走下方平台分流，保留 BUG-221 的双击暂停（移动）/ 全屏（桌面）。
    final bool doubleTapHandled = _handleDoubleTapSeek(
      controlsContext,
      event.position,
    );
    if (doubleTapHandled) return;
    // 走到这里若仍处沉浸锁定态，则必为 full 模式（其余模式已在上方
    // [_immersiveAllowsDoubleTapSeek] 门控早返回：shortcutAndLookup 的跳转改由快捷键
    // 完成，触摸双击不再 seek，也不落入暂停 / 全屏 fallback）。
    // BUG-221: 双击落空（中带，或双击快退快进关闭时任意位置）按平台 + 指针类型分流，
    // 判据见 [resolveVideoDoubleTapCenterAction]：
    // - 移动端：双击 = 播放/暂停。原先双击 → [_toggleVideoFullscreen] → media_kit 全屏路由，
    //   退出时弹回竖屏，用户感知为「双击 = 竖屏」。移动端横屏沉浸态即唯一形态、无「全屏」
    //   语义，双击应等同原生播放器的暂停手势。
    // - 桌面鼠标：保留双击全屏（窗口全屏有意义，走 native window 不碰设备方向）。
    // - 桌面触屏 / 触控笔（Surface，用户 2026-10-05 拍板）：与移动端一致 = 播放/暂停，
    //   不再切全屏（全屏走控制栏按钮）。
    // 播放/暂停受「双击画面播放/暂停」开关（[_asbConfig.doubleTapTogglesPlayback]）门控；
    // 鼠标双击 = 全屏，与播放态无关，不受本开关影响。BUG-3310：不再读桌面鼠标单击那个
    // `tapTogglesPlayback`——配置跨设备同步，电脑上关掉单击暂停会把手机双击暂停一起关掉。
    switch (resolveVideoDoubleTapCenterAction(
      desktopControls: _isDesktopVideoControls,
      touchLikePointer: isTouchLikePointerKind(event.kind),
      doubleTapTogglesPlayback: _asbConfig.doubleTapTogglesPlayback,
    )) {
      case VideoDoubleTapCenterAction.toggleFullscreen:
        unawaited(_toggleVideoFullscreen(controlsContext));
      case VideoDoubleTapCenterAction.togglePlayback:
        unawaited(_controller?.playOrPause() ?? Future<void>.value());
      case VideoDoubleTapCenterAction.none:
        break;
    }
  }

  /// 沉浸锁定态点画面 = 显示 / 遮回当前主字幕（设计案
  /// `docs/specs/2026-10-25-video-immersive-one-hand.md` §3.1，判据
  /// [videoImmersiveTapRevealsSubtitle]）。点在**已显形的字幕字符**上不算——那一下是
  /// 查词（字幕 overlay 的字符命中），再顺手把这句遮回去就成了「点字查词字幕消失」。
  void _maybeToggleImmersiveSubtitleReveal(Offset globalPosition) {
    if (_pictureSubtitleHitAt(globalPosition, exactOnly: true) != null) {
      return;
    }
    _toggleImmersiveSubtitleReveal();
  }

  void _toggleImmersiveSubtitleReveal() {
    if (!videoImmersiveTapRevealsSubtitle(
      immersiveLocked: _immersiveLocked.value,
      tapRevealEnabled: appModel.prefsRepo.videoImmersiveTapReveal,
      obscureMode: appModel.prefsRepo.videoSubtitleObscureMode,
      revealOnInteraction: appModel.prefsRepo.videoSubtitleObscureReveal,
    )) {
      return;
    }
    _subtitleRevealHandle.toggleMainReveal();
  }

  /// TODO-1058：桌面在视频画面上滚鼠标滚轮调音量（上滚增、下滚减，[_volumeStep] 步进，
  /// 复用 [_onVolumeWheel] → [_adjustVolume] → 现有音量通道 + level HUD 反馈）。
  ///
  /// 门控（诚实降级、不与既有语义冲突）：
  /// - 仅桌面（[_isDesktopVideoControls]）——移动端无滚轮；
  /// - 沉浸锁非 full 模式不放行（[_immersiveAllowsFullControls]，滚轮属指针控制，
  ///   与控制条按钮 / 右键菜单同门控；键盘 / 手柄快捷键另走 [_immersiveAllowsShortcuts]）；
  /// - 落在控制条 chrome（底栏 / 顶栏 / 侧栏）上的滚轮不接管：底栏音量控件已有自己的
  ///   [_onVolumeWheel] Listener、进度条 / 列表各有滚动语义，画面级只处理**画面区**的
  ///   滚轮，避免双触发或抢走 chrome 滚动。侧栏打开时一律不接管。
  /// 滚轮是 [PointerSignalEvent]（不进手势竞技场），与长按横拖 seek（TODO-756）、单击
  /// 暂停正交，互不干扰。
  void _handleVideoWheelSignal(PointerSignalEvent event) {
    if (_discLearningBlocked) return;
    if (event is! PointerScrollEvent) return;
    if (!_isDesktopVideoControls) return;
    if (!_immersiveAllowsFullControls) return;
    if (_videoSidePanel.value != null) return;
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (videoPointerHitsChrome(
      globalPosition: event.position,
      viewId: event.viewId,
    )) {
      return; // 落在控件上：交回控件自己的滚轮/滚动语义。
    }
    _onVolumeWheel(controller, event.scrollDelta.dy);
  }

  /// 双击左 / 右区快退 / 快进（TODO-173/BUG-231）。返回 true=已处理（左 / 右区），
  /// 调用方应早返回、不再走平台默认的暂停 / 全屏；false=落在中带或功能
  /// 关闭，调用方继续走 BUG-221 的暂停 / 全屏分流。
  ///
  /// 用 [_videoControlsContext] 的 [RenderBox] 把双击点 [globalPosition] 换成本地坐标
  /// 拿 dx 与可视区宽度（`globalToLocal`），按
  /// 每侧宽度（[VideoAsbplayerConfig.doubleTapZonePercent]，默认三等分）判定：左侧 →
  /// 后退、右侧 → 前进、中间 → 中带（保留暂停 / 全屏）。
  /// [VideoAsbplayerConfig.doubleTapSeekSeconds]：0=关（整体跳过分区）、3/5/10=相对
  /// seek 该秒数、[VideoAsbplayerConfig.kDoubleTapSubtitle]=跳上 / 下一句。
  bool _handleDoubleTapSeek(
    BuildContext controlsContext,
    Offset globalPosition,
  ) {
    final int action = _asbConfig.doubleTapSeekSeconds;
    if (action == 0) return false; // 关：双击全部走暂停/全屏（向后兼容默认）。
    final RenderObject? renderObject = controlsContext.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return false;
    final double width = renderObject.size.width;
    if (width <= 0) return false;
    final double localDx = renderObject.globalToLocal(globalPosition).dx;
    final VideoDoubleTapZone zone = resolveVideoDoubleTapZone(
      dx: localDx,
      width: width,
      percent: _asbConfig.doubleTapZonePercent,
    );
    // 中带：落空，交回平台分流。
    if (zone == VideoDoubleTapZone.center) return false;
    final bool forward = zone == VideoDoubleTapZone.forward;
    // MD3 Expressive：提示改成被点那一侧的涟漪（[VideoM3eDoubleTapRipple]），
    // 取代 OSD 文字条；Apple 保持 OSD（[_VideoChromeSkin.doubleTapFeedback]）。
    void feedback(String label) => _chromeSkin.doubleTapFeedback(
      this,
      forward: forward,
      label: label,
      origin: renderObject.globalToLocal(globalPosition),
    );

    if (action == VideoAsbplayerConfig.kDoubleTapSubtitle) {
      // 字幕模式：双击左/右 = 跳上/下一句（无字幕段回退/前进 seekSeconds 秒，TODO-119/073）。
      unawaited(_skipCueAndPokeControls(forward: forward));
      feedback(
        forward ? t.video_double_tap_next_cue : t.video_double_tap_prev_cue,
      );
    } else {
      // 秒数模式：相对 seek ±action 秒。
      final int deltaMs = (forward ? action : -action) * 1000;
      unawaited(_seekRelative(deltaMs));
      feedback('${forward ? '+' : '-'}${action}s');
    }
    return true;
  }

  /// 桌面右键 = 视频上下文菜单（TODO-048c）。右键松手处 [globalPosition] 作锚点弹
  /// [showMenu] PopupMenu，项全部复用既有动作 helper（不重造）。锚定到
  /// [_videoControlsContext]——它在全屏期间是全屏路由子树的 context（见
  /// [_buildVideoControlsInner] / [VideoControlsFocusGate]），故 showMenu 找到的是
  /// 全屏路由的 Overlay，菜单在窗口与全屏两种场景都能正确浮出（与字幕跳转列表 /
  /// 锁定层同源的全屏安全范式，TODO-069/101）。移动端无次按钮、此回调不触发，且
  /// 这里再门控一次（[_isDesktopVideoControls]）双保险。右键菜单含完整播放控制，沉浸锁
  /// 仅 full 模式允许打开；shortcutAndLookup / lookupOnly / unlockOnly 均不能绕过四段 gate。
  ///
  /// 界面缩放坐标对齐（BUG-260 / BUG-6010）：视频页整页被 [FushiAppUiScaleNeutralizer]
  /// 中和回净缩放=1 的**真实视口空间**，而菜单路由的 Overlay 在全局 [FushiAppUiScale]
  /// 的缩放画布之内，两套坐标差一个 factor=scale。这里不换算：只把右键松手处的窗口
  /// 坐标交给 [showFushiContextMenu]，由菜单路由在自己所在的 Overlay 里沿真实渲染变换链
  /// 换算（`fushiMenuGlobalRectPosition`，见 [_showVideoContextMenu]）；调用点自取
  /// Overlay 做 `globalToLocal` / `localToGlobal(ancestor:)` 正是 context_menu_unified_guard_test
  /// 禁止的二次换算。
  void _handleSecondaryTap(Offset globalPosition) {
    if (!_isDesktopVideoControls) return;
    if (!_immersiveAllowsFullControls) return;
    // BUG-1453：桌面手柄映射器可能先投递 synthetic right-click，GameInput 轮询再在
    // 下一 tick 投递真实按钮。等一个略大于 60 ms poll interval 的有界窗口，再与
    // [_handleVideoGamepadButton] 记录的边沿合并；真实鼠标右键不与手柄边沿重合，照常弹。
    final Duration secondaryTapAt = _videoInputClock.elapsed;
    unawaited(
      Future<void>.delayed(
        VideoGamepadSecondaryTapDeduper.settleDelay,
      ).then<void>((_) {
        if (!mounted ||
            _videoGamepadSecondaryTapDeduper.shouldSuppressSecondaryTap(
              secondaryTapAt,
            )) {
          return;
        }
        _showVideoContextMenu(globalPosition);
      }),
    );
  }

  /// 在 secondary tap / gamepad 双投递去重后，同步解析当前 controls 几何并打开菜单。
  /// 延迟窗口之后才读取 [BuildContext]，全屏切换或退页时会自然读到最新 context / null，
  /// 也不让任何 context 跨 async gap 生存。
  void _showVideoContextMenu(Offset globalPosition) {
    final VideoPlayerController? controller = _controller;
    final BuildContext? ctx = _videoControlsContext;
    if (controller == null || ctx == null || !ctx.mounted) return;
    // 锚点只给窗口坐标：showFushiContextMenu 在菜单路由实际所在的 Overlay 上沿真实
    // 渲染变换链换算（中和器还原 + 全局 FittedBox 缩放都被吸收，BUG-260 同族收口）。
    unawaited(
      showFushiContextMenu<VoidCallback>(
        context: ctx,
        globalPosition: globalPosition,
        items: _buildVideoContextMenuItems(controller),
      ).then((VoidCallback? action) {
        action?.call();
        // 菜单关闭后把键盘焦点还给 Video（覆盖层夺焦后不会自动归还，与其它 sheet
        // 同样的 guardOverlay 收尾）。点中项时其 helper 可能再弹 sheet 并各自归还，
        // 不冲突；未点中（点外部关闭）时这一下把焦点收回。
        _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
      }),
    );
  }

  /// 构造桌面右键上下文菜单项（TODO-048c）。每项 value 是该项动作回调，菜单关闭后由
  /// [_handleSecondaryTap] 统一执行——避免在 onTap 里立刻 pop 再异步执行的时序问题。
  /// 项集对齐桌面控制条按钮（播放/暂停、全屏、速度、字幕轨、音轨、截图、字幕列表、
  /// 锁定、跨字幕制卡），全部复用既有 helper。
  ///
  /// 着色器「对比原画」已从右键菜单移除（BUG-261，用户要求）：该功能改只走 `C` 快捷键
  /// （`ShortcutAction.videoToggleShaderCompare`，见 video_player_shortcuts.dart）与设置页
  /// 进入。[_toggleShaderCompare] 方法与 `C` 接线保留，只删右键这一项；右键不再依赖
  /// 「是否启用着色器」的判定（原 `_hasShadersEnabled` getter 随该项一并移除）。
  List<PopupMenuEntry<VoidCallback>> _buildVideoContextMenuItems(
    VideoPlayerController controller,
  ) {
    FushiPopupMenuItem<VoidCallback> item(
      IconData icon,
      String label,
      VoidCallback onSelected,
    ) => FushiPopupMenuItem<VoidCallback>(
      value: onSelected,
      icon: icon,
      label: label,
    );

    return <PopupMenuEntry<VoidCallback>>[
      if (controller
          .isBlurayNavigationSession) ...<PopupMenuEntry<VoidCallback>>[
        item(
          FushiIcons.toc,
          t.video_disc_top_menu,
          () => unawaited(_runDiscNavigation('menu')),
        ),
        item(
          FushiIcons.menu,
          t.video_disc_popup_menu,
          () => unawaited(_runDiscNavigation('popup')),
        ),
        const PopupMenuDivider(),
      ],
      item(
        Icons.play_arrow,
        t.video_menu_play_pause,
        () => unawaited(controller.playOrPause()),
      ),
      item(Icons.fullscreen, t.video_menu_fullscreen, () {
        final BuildContext? ctx = _videoControlsContext;
        if (ctx != null && ctx.mounted) {
          unawaited(_toggleVideoFullscreen(ctx));
        }
      }),
      item(Icons.speed, t.video_setting_speed, _showSpeedMenu),
      const PopupMenuDivider(),
      item(
        Icons.subtitles,
        t.video_menu_subtitle_track,
        () => _showSubtitleSourceMenu(controller),
      ),
      item(
        Icons.format_list_bulleted,
        t.video_subtitle_list,
        _toggleSubtitleJumpList,
      ),
      if (_driver.offersPlayerContextItems)
        item(
          Icons.audiotrack,
          t.video_audio_track,
          () => _showAudioTrackMenu(controller),
        ),
      // TODO-1158/1159：HLS master（多档码率）或 YouTube 流（懒解析多档）才给画质入口。
      if (_hasQualityMenu)
        item(Icons.high_quality, t.video_quality, _showQualityMenu),
      const PopupMenuDivider(),
      // 截图 / 片段导出要 libmpv 帧或本地文件：网页档（硬件 DRM 画面）不给。
      if (_driver.offersPlayerContextItems) ...<PopupMenuEntry<VoidCallback>>[
        item(
          Icons.photo_camera_outlined,
          t.video_screenshot,
          () => unawaited(_saveScreenshot()),
        ),
        item(
          Icons.subtitles_outlined,
          t.video_screenshot_subtitled,
          () => unawaited(_saveScreenshot(withSubtitles: true)),
        ),
        item(
          Icons.movie_creation_outlined,
          t.video_clip_export,
          () => unawaited(_toggleClipExport()),
        ),
      ],
      item(Icons.lock_outline, t.video_menu_lock, _toggleImmersiveLock),
      // 设置入口（TODO-389）：右键菜单补一项打开视频设置侧栏，与桌面右侧 rail 的
      // `VideoControlButton.settings` 走同一个 [_showPlayerSettings]（→
      // [_showVideoSidePanel](_VideoSidePanelKind.settings)）。图标用 `Icons.tune`
      // 与可配置 settings 按钮（[_controlButtonIcon] 的 VideoControlButton.settings 分支）
      // 保持一致；标签复用既有 `video_settings_title`（侧栏标题同 key，见
      // [_videoSidePanelTitle]）。
      item(Icons.tune, t.video_settings_title, _showPlayerSettings),
    ];
  }
}

/// TODO-1098：把任意视觉体升级为「单击一次 + 长按连触」按钮。用于底栏 seek 前进/后退
/// 与逐帧前进/后退（用户诉求：这些按钮该支持长按）。范式照搬有声书快捷设置的
/// `_RepeatIconButton`（[ReaderQuickSettingsSheet]）：[onLongPressStart] 先触发一次、
/// 500ms 后 `Timer.periodic(100ms)` 连续触发，[onLongPressEnd] 停，dispose 清 Timer。
///
/// 只包按钮自身的手势层，不动画面区 [GestureDetector]（画面长按 = 临时变速，见
/// speed.part.dart）。[child] 自身保留其单击语义（[onTrigger] 同一回调），因此单击
/// 走 child 的 onTap、长按走本包装器的连触 Timer，两者不冲突。
class _VideoRepeatGestureButton extends StatefulWidget {
  const _VideoRepeatGestureButton({
    required this.onTrigger,
    required this.child,
  });

  /// 单次步进回调（长按时按节律重复调用）。
  final VoidCallback onTrigger;

  /// 视觉体（自带单击 onTap → [onTrigger]，长按由本包装器接管）。
  final Widget child;

  /// 长按后首次连触前的延迟（区分单击与长按）。
  static const Duration _initialDelay = Duration(milliseconds: 500);

  /// 连触间隔。
  static const Duration _repeatInterval = Duration(milliseconds: 100);

  @override
  State<_VideoRepeatGestureButton> createState() =>
      _VideoRepeatGestureButtonState();
}

class _VideoRepeatGestureButtonState extends State<_VideoRepeatGestureButton> {
  Timer? _timer;

  void _start() {
    widget.onTrigger();
    _timer = Timer(_VideoRepeatGestureButton._initialDelay, () {
      _timer = Timer.periodic(
        _VideoRepeatGestureButton._repeatInterval,
        (_) => widget.onTrigger(),
      );
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPressStart: (_) => _start(),
      onLongPressEnd: (_) => _stop(),
      onLongPressCancel: _stop,
      child: widget.child,
    );
  }
}

/// 卡片片段回看中暂存、继续观看时补存的播放选择种类（BUG-3490）。
enum _ReviewChoiceKind {
  audioTrack,
  primarySubtitle,
  secondarySubtitle,
  primaryDelay,
  secondaryDelay,
}

/// 视频页交给 [PlaybackHoldSet] 的播放：读页面此刻的控制器（没 load 时什么都不做）。
/// 续播走 [VideoPlayerController.resumePlayback]（不是用户显式的 `play`：播完不重播）。
/// 视频页给 [VideoEpisodeSlot] 的远端流收尾动作：停止上报走回看闸门、释放走来源。
class _PageRemotePlaybackTeardown implements RemotePlaybackTeardown {
  _PageRemotePlaybackTeardown(this._page);

  final _VideoFushiPageState _page;

  @override
  void release(RemotePlaybackInstance playback) =>
      _page._releaseRemotePlayback(playback);

  @override
  Future<void> reportStopped(RemotePlaybackInstance playback, int positionMs) =>
      _page._reportRemotePlaybackStopped(playback, positionMs);

  @override
  Future<void> detach(RemotePlaybackInstance playback) =>
      _page._reportRemotePlaybackStopped(playback, null);
}

class _VideoPlaybackHoldTarget implements PlaybackHoldTarget {
  _VideoPlaybackHoldTarget(this._state);

  final _VideoFushiPageState _state;

  @override
  bool get isPlaying => _state._controller?.isPlaying ?? false;

  @override
  bool get isAtNaturalEnd => _state._controller?.isAtNaturalEnd ?? false;

  /// 最近一次由持有集合下发的暂停 / 续播（手机遥控查词要等它做完再回读播放态）。
  Future<void> settled = Future<void>.value();

  @override
  void pause() {
    unawaited(settled = _state._controller?.pause() ?? Future<void>.value());
  }

  @override
  void resume() {
    unawaited(
      settled = _state._controller?.resumePlayback() ?? Future<void>.value(),
    );
  }

  /// 制卡试听正借着播放头：停下那段试听（不作废归位点，对话框关时照常放回去）。
  /// 没在试听返回 false。
  bool stopPreview() {
    final VideoPlayerController? controller = _state._controller;
    if (controller == null || !controller.isRangePreviewing) return false;
    unawaited(settled = controller.stopPlayRange());
    return true;
  }
}

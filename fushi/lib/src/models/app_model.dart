import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:fushi/src/startup/uninterruptible_tasks.dart';
import 'package:fushi/src/startup/user_exit_gate.dart';
import 'package:fushi/src/sync/shared_plugin_store.dart';
import 'package:fushi/src/restricted/tracking_plugin_feature.dart';
import 'package:fushi/src/restricted/music_plugin_feature.dart';
import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:fushi/src/restricted/downloads_feature.dart';
import 'package:fushi/src/models/download_center.dart';
import 'package:fushi/src/sync/interconnect_network_check.dart'
    show InterconnectNetworkCheckServices;
import 'package:fushi/src/sync/sync_host_assembly.dart';

import 'package:fushi_engine/updates/release_model.dart';
// archive/archive_io moved to DictionaryImportManager
// audio_service moved to AudioController
// external_app_launcher moved to AnkiIntegration
import 'package:flutter/foundation.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/anki/auto_reposition_failure.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/corpus/library_corpus_service.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/metadata/book_art_store.dart';
import 'package:fushi/src/media/import/import_inbox.dart';
import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart'
    show SourceLibraryScanner, appScanSubtitleLanguagePreference;
import 'package:fushi_engine/media/video/subtitle/subtitle_language_target.dart'
    show resolveSubtitleLanguageTarget;
import 'package:fushi/src/models/app_pref_mirrors.dart';
import 'package:fushi/src/models/asset_licenses.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/updates/host_self_update_service.dart';
import 'package:fushi/src/updates/whats_new.dart';
import 'package:fushi/src/utils/misc/build_version.dart'
    show resolveCurrentAppVersion;
import 'package:fushi/src/updates/app_update_check.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/app_updates_host.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/models/browser_extension_host.dart';
import 'package:fushi/src/sync/extension_font_api.dart';
import 'package:fushi/src/models/dictionary_lookup_service.dart';
import 'package:fushi/src/models/dictionary_maintenance_service.dart';
import 'package:fushi_engine/media/collections/remote_series_overlay.dart'
    show VirtualCollectionRegistry;
import 'package:fushi_engine/media/metadata/books/rakuten_books.dart'
    show RakutenBooksCredentials;
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart'
    show isMediaServerVideoPath;
import 'package:fushi_engine/media/video/media_server/media_server_client_identity.dart'
    show mediaServerClientIdentity, resolveMediaServerClientIdentity;
import 'package:fushi_engine/media/video/disc/legacy_disc_stream_rows.dart';
import 'package:fushi/src/media/video/video_resume.dart';
import 'package:fushi/src/media/video/airing_calendar_loader.dart'
    show AiringCalendarHost;
import 'package:fushi_engine/media/video/video_storage.dart' show VideoStorage;
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/video_library_update_probe.dart';
import 'package:fushi/src/pages/implementations/updates_center_open.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart'
    show openFeedbackTicket;
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsDayContext, SrsGen4Migration, SrsGenState;
import 'package:path/path.dart' as path;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:http/http.dart' as http;
import 'package:fushi/src/utils/misc/app_icon_apply.dart'
    show reloadAppIconAfterLayoutMove;
import 'package:fushi/src/utils/misc/screen_wakelock.dart';
import 'package:fushi/src/utils/misc/storage_readonly_notice.dart';
import 'package:fushi/src/utils/misc/system_tts.dart'
    show systemTtsDictionaryLanguages;
import 'package:fushi/src/creator/actions/add_to_stash_action.dart';
import 'package:fushi/src/creator/actions/copy_to_clipboard_action.dart';
import 'package:fushi/src/creator/actions/play_audio_action.dart';
import 'package:fushi/src/creator/actions/share_action.dart';
import 'package:fushi/src/creator/enhancement.dart';
import 'package:fushi/src/creator/enhancements/audio_recorder_enhancement.dart';
import 'package:fushi/src/creator/enhancements/camera_enhancement.dart';
import 'package:fushi/src/creator/enhancements/clear_field_enhancement.dart';
import 'package:fushi/src/creator/enhancements/crop_image_enhancement.dart';
import 'package:fushi/src/creator/enhancements/local_audio_enhancement.dart';
import 'package:fushi/src/creator/enhancements/open_stash_enhancement.dart';
import 'package:fushi/src/creator/enhancements/pick_audio_enhancement.dart';
import 'package:fushi/src/creator/enhancements/pick_image_enhancement.dart';
import 'package:fushi/src/creator/enhancements/pop_from_stash_enhancement.dart';
import 'package:fushi/src/creator/enhancements/save_tags_enhancement.dart';
import 'package:fushi/src/creator/enhancements/search_dictionary_enhancement.dart';
import 'package:fushi/src/creator/enhancements/sentence_picker_enhancement.dart';
import 'package:fushi/src/creator/enhancements/text_segmentation_enhancement.dart';
import 'package:fushi/src/creator/field.dart';
import 'package:fushi/src/creator/fields/audio_field.dart';
import 'package:fushi/src/creator/fields/audio_sentence_field.dart';
import 'package:fushi/src/creator/fields/cloze_after_field.dart';
import 'package:fushi/src/creator/fields/cloze_before_field.dart';
import 'package:fushi/src/creator/fields/cloze_inside_field.dart';
import 'package:fushi/src/creator/fields/collapsed_meaning_field.dart';
import 'package:fushi/src/creator/fields/context_field.dart';
import 'package:fushi/src/creator/fields/cue_sentence_field.dart';
import 'package:fushi/src/creator/fields/expanded_meaning_field.dart';
import 'package:fushi/src/creator/fields/frequency_field.dart';
import 'package:fushi/src/creator/fields/furigana_field.dart';
import 'package:fushi/src/creator/fields/hidden_meaning_field.dart';
import 'package:fushi/src/creator/fields/image_field.dart';
import 'package:fushi/src/creator/fields/meaning_field.dart';
import 'package:fushi/src/creator/fields/notes_field.dart';
import 'package:fushi/src/creator/fields/pitch_accent_field.dart';
import 'package:fushi/src/creator/fields/reading_field.dart';
import 'package:fushi/src/creator/fields/sentence_field.dart';
import 'package:fushi/src/creator/fields/tags_field.dart';
import 'package:fushi/src/creator/fields/term_field.dart';
import 'package:fushi/src/creator/quick_action.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/models/content_language.dart'
    show resolveContentLanguage;
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/media_type.dart';
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_pdf_source.dart';
import 'package:fushi/src/media/types/dictionary_media_type.dart';
import 'package:fushi/src/media/types/reader_media_type.dart';
import 'package:fushi/src/pages/implementations/dictionary_dialog_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_import_action.dart';
import 'package:fushi/src/pages/implementations/example_sentences_dialog_page.dart';
import 'package:fushi/src/pages/implementations/open_stash_dialog_page.dart';
import 'package:fushi/src/pages/implementations/profile_management_page.dart';
import 'package:fushi/src/pages/implementations/text_segmentation_dialog_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_transitions_themes.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/section_tab_order.dart'
    show
        PrefsSectionTabOrderStore,
        SectionTabOrderStore,
        sectionTabOrderAppFallback;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/learning_audio_ducking.dart'
    show effectiveLearningAudioDucking, learningAudioDuckingEnabledReader;
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kLearningAudioDuckOthersPref;
import 'package:fushi/src/settings/setting_applicability.dart'
    show SettingApplicabilityInputs;
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi/src/utils/misc/word_audio_resolver.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi/src/media/collections/library_organize_runner.dart'
    show LibraryOrganizeAutoHost, installLibraryOrganizeAutomatic;
import 'package:fushi/src/media/library_curate/library_curate_auto.dart'
    show LibraryCurateAutoHost, installLibraryCurateAutomatic;
import 'package:fushi/src/media/collections/collection_ai_order.dart'
    show installCollectionAiOrderSettings;
import 'package:fushi/src/media/override_thumbnail_migration.dart';
import 'package:fushi_engine/ai/ai_relay.dart' show aiRelayTransport;
import 'package:fushi/src/ai/ai_interconnect_relay.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/onboarding/recommended_pack_tutorial_state.dart';
import 'package:fushi/src/ops/op_gates.dart' show OpGatesHost;
import 'package:fushi/src/second_screen/second_screen_controller.dart';
import 'package:fushi/src/second_screen/second_screen_host.dart';
import 'package:fushi/src/srs/srs_app_host.dart';
import 'package:fushi/src/mining/metadata/galgame_source_credentials.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi/src/srs/srs_profile_stores.dart';
import 'package:fushi/src/srs/srs_storage_host.dart';
import 'package:fushi/src/srs/srs_auto_reposition.dart';
import 'package:fushi/src/srs/srs_write_relay.dart';
import 'package:fushi/src/srs/srs_write_relay_channel.dart';
import 'package:fushi/src/storage/android_stray_library_merge.dart';
import 'package:fushi/src/storage/library_content_audit.dart';
import 'package:fushi/src/storage/library_sentinel.dart';
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/storage/app_host_steps.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/books_directory.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi/src/storage/download_root_migrator.dart';
import 'package:fushi/src/storage/export_directory.dart';
import 'package:fushi/src/storage/installer_data_root_bootstrap.dart';
import 'package:fushi/src/storage/storage_usage_service.dart'
    show StorageUsageService;
import 'package:fushi/src/startup/after_initialise_wiring.dart';
import 'package:fushi/src/startup/startup_preparation.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/startup/startup_timeline.dart';
import 'package:fushi/src/utils/net/app_network_bindings.dart';
import 'package:fushi/src/media/drag_drop/desktop_drop_reinitializer.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/profile/combo/srs_library_resolver.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/anki/anki_settings_drift_store.dart';
import 'package:fushi/src/media/floating_dict_channel.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi/src/models/app_ui_font_chain.dart';
import 'package:fushi/src/sync/browser_extension_font_catalog.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_host_directory.dart'
    show srsRenameHostDirectories;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi/src/dictionary/transform_description_locale.dart';
import 'package:fushi/src/reader/dictionary_style_css.dart';
import 'package:fushi/src/reader/eink_full_refresh.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/lookup/advanced_mining_handoff.dart';
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi_engine/dictionary/dictionary_install.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/lookup_ime_channel.dart';
import 'package:fushi/src/lookup/lookup_ime_language.dart';
import 'package:fushi/src/media/tracking/tracking_series_card_open.dart'
    show TrackingSeriesCardHost;
import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import 'package:fushi_engine/models/dictionary_directory.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/media_history_repository.dart';
import 'package:fushi/src/models/prefs_core_access.dart'
    show StateKeyListenable, kAppModelStateKeyPrefix;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/library/manga_tracking_progress.dart';
import 'package:fushi/src/media/tracking/book_link_hints.dart';
import 'package:fushi/src/media/tracking/tracking_plugin_gate.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_reshelf.dart';
import 'package:fushi/src/media/manga/download/manga_download_auto_ocr.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/media/manga/import/manga_import_auto_ocr.dart';
import 'package:fushi_engine/media/manga/manga_import_events.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart'
    show deleteRemovedMangaOcrModelDirs;
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart'
    show GoogleLensDisclosureScene, hasGoogleLensDisclosure;
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart'
    show MangaStreamOcrSetup, prepareMangaStreamOcr;
import 'package:fushi_engine/utils/net/download_timeouts.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_api.dart'
    show AudiobookshelfApi;
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/audiobook/remote/jellyfin_remote_playback.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_account_apis.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_sync_service.dart';
import 'package:fushi/src/media/audiobook/remote/audiobookshelf_remote_playback.dart';
import 'package:fushi/src/media/discovery/audiobookshelf_server_config.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_runtime.dart';
import 'package:fushi_engine/media/video/library/video_library_maintenance.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/youtube_metadata_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:fushi_engine/media/tracking/tracking_provider.dart'
    show TrackingProvider;
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:fushi_engine/media/tracking/remote_anime_link.dart';
import 'package:fushi_engine/media/video/metadata/anime_identity_mapping.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart'
    show VideoSourceScrapeTaskController;
import 'package:fushi/src/asr_host/asr_host.dart'
    show createAsrTranscriptionService, isAsrSupported;
import 'package:fushi/src/media/audiobook/audiobook_auto_transcribe.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show BookAudiobookTranscribePort, folderImportTranscribeEnabled;
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart'
    show importTranscribedAudiobook;
import 'package:fushi/src/ai/agent/ai_agent_assistant_host.dart'
    show AppAssistantHostContext;
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_controller.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_messages.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_settings.dart';
import 'package:fushi/src/sync/auto_backup/backup_folder_mirror.dart'
    show
        AutoBackupMirrorFolder,
        BackupMirrorException,
        backupDeviceKey,
        kBackupMirrorErrorCloudAuth,
        kBackupMirrorErrorCloudUnreachable;
import 'package:fushi/src/sync/auto_backup/backup_folder_platform.dart';
import 'package:fushi/src/sync/auto_backup/cloud_backup_mirror.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart'
    show fileStoreOf, liveHostOf;
import 'package:fushi/src/sync/sync_backend.dart'
    show
        SyncAuthError,
        SyncBackend,
        SyncBackendType,
        SyncPeerUnreachableError,
        SyncRemote,
        syncChannelScopeOf;
import 'package:fushi/src/sync/sync_resource_locks.dart'
    show syncChannelResource, syncResourceLocks;
import 'package:fushi/src/sync/sync_transient_error.dart'
    show retryTransientSync;
import 'package:fushi_engine/sync/interconnect_device_name.dart'
    show resolveInterconnectDeviceName;
import 'package:fushi/src/sync/auto_backup/backup_activity_gate.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_actions.dart'
    show RestorePointActionsHost;
import 'package:fushi_engine/sync/host_jobs/file_content_hash_cache.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_engine/sync/host_identity.dart'
    show HostIdentity, HostIdentityBook;
import 'package:fushi/src/sync/app_host_services.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/interconnect_source_share_kinds.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/host_keyed_state.dart'
    show bindSrsDirectoryRenamer;
import 'package:fushi/src/mining/local_mining_inputs.dart'
    show localMiningInputs;
import 'package:fushi/src/sync/sync_folder_recovery.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/media/video/media_server/media_server_route_failover.dart';
import 'package:fushi/src/sync/plex_settings_widget.dart'
    show mediaServerRouteFailoverForRepository;
import 'package:fushi/src/media/video/media_server/media_server_library.dart'
    show mediaServerTrackingEpisodeOf;
import 'package:fushi/src/models/theme_notifier.dart' as theme_notifier;
import 'package:fushi/src/models/theme_notifier.dart'
    show ThemeNotifier, CustomThemeEntry;
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/models/library_landing.dart';
import 'package:fushi/src/media/music/music_view_style.dart'
    show MusicViewStyleStore;
import 'package:fushi/src/media/music/server/music_servers.dart'
    show loadMusicServerBindings;
import 'package:fushi/src/media/music/server/music_server_playback_reporter.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerBrowser, MusicServerItemKind;
import 'package:fushi/src/media/music/server/music_server_favorites.dart'
    show MusicServerFavoriteStore;
import 'package:fushi/src/media/music/server/music_server_offline_queue.dart'
    show MusicServerOfflineQueue, musicServerUnreachable;
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinTransportException;
import 'package:fushi/src/media/music/music_library_scanner.dart'
    show onMusicSourceScanned;
import 'package:fushi/src/media/source_library/game_source_scanner.dart'
    show onGameSourceScanned;
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi/src/media/music/download_release_audio_intake.dart';
import 'package:fushi/src/media/music/video_audio_to_music_migration.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart'
    show defaultVideoSubtitleJobsRoot;
import 'package:fushi/src/media/music/plugin_client/music_plugin_gate.dart';
import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show MusicServerBinding;
import 'package:fushi/src/media/music/server/music_server_download_index.dart';
import 'package:fushi/src/media/audiobook/audiobook_material_service.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_host.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_routing.dart';
import 'package:fushi/src/migration/migration_readonly.dart';
import 'package:fushi/src/migration/migration_target_channel.dart';
import 'package:fushi/src/models/audio_source_config.dart';
import 'package:fushi/src/models/file_export_manager.dart';
import 'package:fushi/src/models/local_audio_manager.dart';
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi/src/models/anki_integration.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart';
import 'package:fushi/src/sync/interconnect_host_fanout.dart'
    show InterconnectHostFanout;
import 'package:fushi/src/sync/remote_dictionary_catalog_service.dart';
import 'package:fushi/src/sync/dictionary_transfer_service.dart';
import 'package:fushi/src/sync/interconnect_dictionary_lookup_section.dart'
    show applyInterconnectHostLookupIntent;
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi/src/mining/galgame_add_flow.dart'
    show adoptSourceScannedGames;
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/mining/mining_destination_chooser.dart'
    show MiningDestinationHost;
import 'package:fushi/src/sync/manual_sync_preflight.dart'
    show ManualSyncPreflightHost;
import 'package:fushi/src/models/module_registry.dart' show isAiModuleEnabled;
import 'package:fushi/src/settings/settings_schema.dart'
    show resetSettingsSchemaCache;
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi/src/sync/texthooker_ws_client_manager.dart';
import 'package:fushi/src/sync/fushi_api_server.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/shortcut_preferences.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/platform/android/android_notification_channels.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/stats/study_goal_host.dart';
import 'package:fushi/src/stats/study_goal_record.dart'
    show StudyGoalReviewsHidden, studyGoalReviewsHiddenFor;
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/import/external_storage_access.dart';
import 'package:fushi/src/restricted/mihon_feature.dart';

export 'package:fushi/src/lookup/lookup_edge_punctuation.dart'
    show leadingPunctuationStripUnits;
// TODO-930: re-export the multi-theme value type so `fushi/models.dart`
// consumers (theme swatch row, CustomThemePage) can name it.
export 'package:fushi/src/models/theme_notifier.dart'
    show CustomThemeEntry, ThemePreset, ThemeAccentOverrideSource;
export 'package:fushi/src/stats/study_goal_period.dart' show StudyGoalPeriod;

export 'package:fushi/src/models/local_audio_manager.dart'
    show LocalAudioDbEntry, InvalidLocalAudioDbException, LocalAudioManager;
export 'package:fushi_engine/models/local_audio_source_pref.dart'
    show LocalAudioSourcePref;
export 'package:fushi/src/models/audio_source_config.dart'
    show AudioSourceConfig, AudioSourceKind;

/// A list of fields that the app will support at runtime.
final List<Field> globalFields = List<Field>.unmodifiable([
  SentenceField.instance,
  CueSentenceField.instance,
  TermField.instance,
  ReadingField.instance,
  MeaningField.instance,
  NotesField.instance,
  ImageField.instance,
  AudioField.instance,
  AudioSentenceField.instance,
  PitchAccentField.instance,
  FuriganaField.instance,
  FrequencyField.instance,
  ContextField.instance,
  ClozeBeforeField.instance,
  ClozeInsideField.instance,
  ClozeAfterField.instance,
  ExpandedMeaningField.instance,
  CollapsedMeaningField.instance,
  HiddenMeaningField.instance,
  TagsField.instance,
]);

/// A list of media types that the app will support at runtime.
final Map<String, Field> fieldsByKey = Map.unmodifiable(
  Map<String, Field>.fromEntries(
    globalFields.map((field) => MapEntry(field.uniqueKey, field)),
  ),
);

// LocalAudioDbEntry moved to local_audio_manager.dart, re-exported above.

/// A global [Provider] for app-wide configuration and state management.
final appProvider = AuditedAppProvider<AppModel>((ref) {
  return AppModel(ref.read(platformServicesProvider));
});

// ── 五个域服务各自的 Riverpod 入口（架构重构 F7）────────────────────
//
// 偏好、主题、词典仓库、媒体 / 搜索历史、音频控制早已是独立的服务类，但以前只能经
// `ref.watch(appProvider).prefsRepo` 这类直取路径拿到：调用方要依赖 `AppModel` 这个类型，
// 还要订阅它的全局广播。这里给每个服务一个 Provider，调用方直接 `ref.watch` / `ref.read`
// 它；`AppModel` 只是装配方（建服务、按库会话换代）。
//
// 换代：服务实例随库会话换（切库 / 切配置），Provider 用 `appProvider.select` 取当前一代，
// 换代时依赖方跟着拿到新实例。
//
// 重建粒度：偏好仓库、主题、媒体历史本身是 [ChangeNotifier]，它们的 Provider 在服务通知时
// 通知依赖方——与以前经 `AppModel` 全局广播收到的通知一一对应，但不再被别的域的变化牵连。
// 词典仓库与音频控制不是 [Listenable]（它们的变化以前就由 `AppModel` 显式广播），Provider
// 只在换代时变；要跟词典内容变化重建的界面仍订阅对应的通知源（见各自文档）。
//
// 写在 `app_model.dart` 里而不是单独一个文件：它们要 `appProvider`，单独成文件就会被页面
// import 进大 import 环（`import_cycle_guard_test`，与 [secondScreenControllerProvider] 同理）。
//
// `AppModel` 之外不再新写 `appModel.prefsRepo` / `.themeNotifier` / `.dictRepo` /
// `.mediaHistoryRepo` / `.audioCtrl` 这类直取路径（`app_model_domain_access_ratchet_test`
// 按文件计数，只减不增）。

/// 依赖方跟着 [service] 的通知重建；Provider 重算（换代）或销毁时退订。
T _followService<T extends Listenable>(Ref<T> ref, T service) {
  void onChanged() => ref.notifyListeners();
  service.addListener(onChanged);
  ref.onDispose(() => service.removeListener(onChanged));
  return service;
}

/// 本代的数据库句柄，只在换库（恢复 / 切数据根）时变。
///
/// 只要数据库的 provider 一律订它，不要 `watch(appProvider)`：AppModel 转发偏好、主题、
/// 同步宿主等几十处通知，订整个模型等于每改一次设置就重跑一遍查询。数据变了怎么刷新见
/// `media/db_backed_provider.dart`（`provider_app_model_scope_guard_test` 钉住这两条）。
final Provider<FushiDatabase> fushiDatabaseProvider = Provider<FushiDatabase>(
  (Ref<FushiDatabase> ref) =>
      ref.watch(appProvider.select((AppModel m) => m.database)),
);

/// 本代已装载的偏好仓库（没装载就读抛，与 `AppModel.prefsRepo` 同一判据）。按键粒度的
/// 订阅用 `prefProvider(key)`；这里给要调仓库方法、读多项偏好的调用方。
final Provider<PreferencesRepository> preferencesRepositoryProvider =
    AuditedServiceProvider<PreferencesRepository>(
      (Ref<PreferencesRepository> ref) => _followService(
        ref,
        ref.watch(appProvider.select((AppModel m) => m.prefsRepo)),
      ),
      carries: DeclaredReads.anyPref,
    );

/// 本代的互联网络检测服务（配对列表仓库 + 偏好仓库，随库会话换代）。打开检测页、弹
/// 「连不上主机 · 检测网络」提示的调用方读它注入：检测页本身不 import `AppModel`（否则会
/// 被设置 / 主页 / 助手页拖进大 import 环）。
final Provider<InterconnectNetworkCheckServices>
interconnectNetworkCheckServicesProvider =
    Provider<InterconnectNetworkCheckServices>(
      (Ref<InterconnectNetworkCheckServices> ref) =>
          InterconnectNetworkCheckServices(
            repo: SyncRepository(ref.watch(fushiDatabaseProvider)),
            prefs: ref.watch(appProvider.select((AppModel m) => m.prefsRepo)),
          ),
    );

/// 本代的主题（配色、界面缩放、自定义主题、纸张）。
final Provider<ThemeNotifier> themeProvider =
    AuditedServiceProvider<ThemeNotifier>(
      (Ref<ThemeNotifier> ref) => _followService(
        ref,
        ref.watch(appProvider.select((AppModel m) => m.themeNotifier)),
      ),
    );

/// 把台词文字套上 [FontTarget.gameLookup] 字体（[AppModel.applyGameTextFont]）。字体清单
/// 重读（[AppModel.refreshAppFont]）时换一个新函数，依赖方随之重建。
final Provider<TextStyle? Function(TextStyle? base)> gameTextFontProvider =
    Provider<TextStyle? Function(TextStyle? base)>((
      Ref<TextStyle? Function(TextStyle? base)> ref,
    ) {
      final AppModel model = ref.watch(appProvider.notifier);
      ref.watch(appProvider.select((AppModel m) => m._gameLookupFontFamilies));
      // 闭包而不是方法 tear-off：后者每次都相等，字体换了也不会通知依赖方。
      return (TextStyle? base) => model.applyGameTextFont(base);
    });

/// 本代的媒体 / 搜索历史仓库。
final Provider<MediaHistoryRepository> mediaHistoryProvider =
    AuditedServiceProvider<MediaHistoryRepository>(
      (Ref<MediaHistoryRepository> ref) => _followService(
        ref,
        ref.watch(appProvider.select((AppModel m) => m.mediaHistoryRepo)),
      ),
    );

/// 本代的词典仓库（没有开着的库会话就读抛，与 `AppModel.dictRepo` 同一判据）。只在换代时变。
final Provider<DictionaryRepository> dictionaryRepositoryProvider =
    AuditedServiceProvider<DictionaryRepository>(
      (Ref<DictionaryRepository> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.dictRepo)),
    );

/// 进程级的查词服务（[DictionaryLookupService]）。实例不换代（依赖现取），只随 [appProvider]
/// 换模型时变。
final Provider<DictionaryLookupService> dictionaryLookupProvider =
    AuditedServiceProvider<DictionaryLookupService>(
      (Ref<DictionaryLookupService> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.dictionaryLookup)),
    );

/// 进程级的词典维护服务（[DictionaryMaintenanceService]）。
final Provider<DictionaryMaintenanceService> dictionaryMaintenanceProvider =
    AuditedServiceProvider<DictionaryMaintenanceService>(
      (Ref<DictionaryMaintenanceService> ref) => ref.watch(
        appProvider.select((AppModel m) => m.dictionaryMaintenance),
      ),
    );

/// 进程级的更新提醒域（[AppUpdatesHost]）。更新中心投递服务随库会话换代，经
/// [AppUpdatesHost.feed] 现取。
final Provider<AppUpdatesHost> appUpdatesProvider =
    AuditedServiceProvider<AppUpdatesHost>(
      (Ref<AppUpdatesHost> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.appUpdates)),
    );

/// 进程级的下载中心（[DownloadCenter]）：下载根、下载流水线运行时、内置引擎。依赖方跟着
/// 它的通知重建（下载根换了、运行时起来 / 重建了、下载中心启动完成）。
final Provider<DownloadCenter> downloadCenterProvider =
    AuditedServiceProvider<DownloadCenter>(
      (Ref<DownloadCenter> ref) => _followService(
        ref,
        ref.watch(appProvider.select((AppModel m) => m.downloadCenter)),
      ),
    );

/// 进程级的发现域（[DiscoveryHost]）：发现源注册表、BT 站、停用清单、发现下载队列。依赖方
/// 跟着它的通知重建（源注册表重建了、BT 站 / 停用清单改了）。
final Provider<DiscoveryHost> discoveryHostProvider =
    AuditedServiceProvider<DiscoveryHost>(
      (Ref<DiscoveryHost> ref) => _followService(
        ref,
        ref.watch(appProvider.select((AppModel m) => m.discoveryHost)),
      ),
    );

/// 进程级的浏览器扩展域（[BrowserExtensionHost]）：Fushi API server、扩展端点核心、扩展
/// 弹窗外观。它的可观察状态各有 [ValueNotifier]，本 provider 不跟随通知重建。
final Provider<BrowserExtensionHost> browserExtensionHostProvider =
    AuditedServiceProvider<BrowserExtensionHost>(
      (Ref<BrowserExtensionHost> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.browserExtensionHost)),
    );

/// 进程级的在线源域（[OnlineSourcesHost]）：Mihon / LNReader 扩展宿主、在线漫画书架服务、扩展
/// 后台更新检查。原实现从不广播，本 provider 只在换模型时变。
final Provider<OnlineSourcesHost> onlineSourcesHostProvider =
    AuditedServiceProvider<OnlineSourcesHost>(
      (Ref<OnlineSourcesHost> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.onlineSourcesHost)),
    );

/// 进程级的有声书会话域（[AudiobookSessionHost]）：常驻有声书会话、后台听书、悬浮字幕开关。依赖方
/// 跟着它的通知重建（后台听书起停、悬浮字幕开关翻转）。
final Provider<AudiobookSessionHost> audiobookHostProvider =
    AuditedServiceProvider<AudiobookSessionHost>(
      (Ref<AudiobookSessionHost> ref) => _followService(
        ref,
        ref.watch(appProvider.select((AppModel m) => m.audiobookHost)),
      ),
    );

/// 进程级的音乐域（[MusicHost]）：音乐会话、插件、歌词、音效 / 输出偏好。依赖方跟着它的通知重建
/// （续播模式、单曲音质覆盖改了）。
final Provider<MusicHost> musicHostProvider = AuditedServiceProvider<MusicHost>(
  (Ref<MusicHost> ref) => _followService(
    ref,
    ref.watch(appProvider.select((AppModel m) => m.musicHost)),
  ),
);

/// 本地发音库（登记、库副本导入 / 回收、子来源偏好）。随每次初始化新建（没初始化就读抛，与
/// `AppModel.prefsRepo` 同一判据）；登记本身存在偏好里，要跟登记变化重建的界面同时订阅
/// [preferencesRepositoryProvider]。
final Provider<LocalAudioManager> localAudioProvider =
    AuditedServiceProvider<LocalAudioManager>(
      (Ref<LocalAudioManager> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.localAudioManager)),
    );

/// 弹窗 / 悬浮词典入口（`:popup` 进程热复用对账、弹窗写回偏好重读、「在弹窗里查」、弹窗外观
/// 与词典 CSS 输入）。进程级。
final Provider<PopupDictionaryEntry> popupDictionaryEntryProvider =
    AuditedServiceProvider<PopupDictionaryEntry>(
      (Ref<PopupDictionaryEntry> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.popupDictionary)),
    );

/// 进程级的互联域（[SyncHostAssembly]）：LAN 互联服务端装配、远程查词 / 挖词 / 历史、互联「保存到」、
/// 游戏串流制卡、同步冲突 / 删除确认弹窗与同步后刷新、浏览器扩展按配置视图处理请求。依赖方跟着它的
/// 通知重建（同步落库后的刷新、删除传播应用完、对端删了本地音频库）。
final Provider<SyncHostAssembly> syncHostProvider =
    AuditedServiceProvider<SyncHostAssembly>(
      (Ref<SyncHostAssembly> ref) => _followService(
        ref,
        ref.watch(appProvider.select((AppModel m) => m.syncHost)),
      ),
    );

/// 进程级的音频控制（播放流、音频 handler）。
final Provider<AudioController> audioControllerProvider =
    AuditedServiceProvider<AudioController>(
      (Ref<AudioController> ref) =>
          ref.watch(appProvider.select((AppModel m) => m.audioCtrl)),
    );

/// [sectionTabOrderAppFallback] 的应用实现：读写偏好。它在初始化里装上，二级页签只在
/// 初始化完成后的界面里出现，那时根 `ProviderScope` 在、偏好已装载；取不到容器就抛。
SectionTabOrderStore _appSectionTabOrderStore(BuildContext context) {
  final AppModel app = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appProvider);
  return PrefsSectionTabOrderStore(app.prefsRepo);
}

/// App-wide second-screen controller (main engine). Starts itself once the
/// AppModel's preferences are loaded. Defined here rather than next to
/// [SecondScreenController] so that file stays out of the AppModel import
/// cycle (`test/build/import_cycle_guard_test.dart`): the controller only gets
/// the narrow `PrefStore` interface injected.
final ChangeNotifierProvider<SecondScreenController>
secondScreenControllerProvider = ChangeNotifierProvider<SecondScreenController>(
  (Ref ref) {
    final AppModel appModel = ref.read(appProvider);
    final SecondScreenController controller = SecondScreenController(
      prefs: () => appModel.prefsRepo,
      host: SecondScreenHost.forCurrentPlatform(),
    );
    void maybeStart() {
      if (appModel.isInitialised) unawaited(controller.start());
    }

    appModel.addListener(maybeStart);
    ref.onDispose(() => appModel.removeListener(maybeStart));
    maybeStart();
    return controller;
  },
);

/// A global [Provider] for maintaining visible once state.
final visibleOnceProvider = StateProvider.autoDispose
    .family<bool, DictionaryEntry>((ref, entry) => false);

/// A global [Provider] for listening to search term changes in PIP mode.
final pipSearchTermProvider = StateProvider<String>((ref) => '');

/// A global [Provider] for listening to search term position changes in PIP mode.
final pipSearchPositionProvider = StateProvider<int>((ref) => 0);

// Theme helper functions moved to theme_notifier.dart.
// Re-export for backward compatibility.
ColorScheme buildFushiColorScheme({
  required Color seedColor,
  required Brightness brightness,
  DynamicSchemeVariant variant = theme_notifier.kFushiDefaultSchemeVariant,
  Color? primary,
  Color? secondary,
  Color? tertiary,
  Color? primaryContainer,
  Color? surface,
  bool neutralDerived = false,
  bool pureBlack = false,
}) => theme_notifier.buildFushiColorScheme(
  seedColor: seedColor,
  brightness: brightness,
  variant: variant,
  primary: primary,
  secondary: secondary,
  tertiary: tertiary,
  primaryContainer: primaryContainer,
  surface: surface,
  neutralDerived: neutralDerived,
  pureBlack: pureBlack,
);

/// 三条初始化入口（见 `AppModel._recordInitFailure`）：失败落到哪种终态由入口决定。
enum _InitOutlet {
  /// 主进程 [AppModel.initialise]：根组件有专屏。
  main,

  /// `:popup` 查词进程 [AppModel.initialiseForDictionaryPopup]：只有「初始化失败」屏。
  dictionaryPopup,

  /// 无界面的复习写入宿主 [AppModel.initialiseForSrsWriteHost]：等待方只认 initError。
  srsWriteHost,
}

/// [normalizeLookupTerm] 在查词前用 [lookupEdgePunctuationRegex]（`^[\p{P}\p{S}]+|[\p{P}\p{S}]+$`）
/// 剥掉查询串的**句首/句尾**标点/符号（『「"( 等），引擎才从剥离串的 0 位去屈折/前缀
/// 匹配，`bestLength` 也以剥离串为坐标系。返回原始串**句首**被剥掉的 UTF-16 code unit
/// 数（无句首标点=0）。剪贴板面板的句子横幅显示的是**原始**句子（含句首标点），整词
/// 高亮起点必须右移这段长度，否则高亮左移吞进句首括号、右缺词尾（BUG-773）。
///
/// 与 [normalizeLookupTerm] 共用同一条正则（单一真相）：只取句首分支
/// （`match.start == 0` 的命中）；只有句尾标点时命中不在句首，返回 0。
///
/// 实现与正则住在 `lookup/lookup_edge_punctuation.dart`（取词层也要用），此处 re-export。

/// 「按中文处理（引擎双向展开简体 ↔ 繁體拼写）」的唯一判据（反馈 3FY6vTqwV-）。
///
/// * 查词语言已知（[lookupLanguage] 非空：远端声明 / 媒体页登记 / 全局默认内容语言）→
///   只看它是不是中文。日语书里查「学生」不会因为装了中文词典就多出繁體变体。
/// * 查词语言未知 → 看启用的 term 词典里有没有声明为中文的
///   （[DictionarySelection.hasChineseTermDictionary]）。首页 / 查词页的独立查词
///   没有任何媒体页登记语言，全局默认内容语言出厂为空——此前这里一律 false，学中文、
///   没去设「默认内容语言」的用户在查词页永远查不到另一种字形的词条。
///   语言未知时查词集合里的中文词典就是「这次可能是中文」的唯一可读证据；App 里
///   不存在「学习语言 / Profile 目标语言」这一设置（`targetLanguage` 已于 2026-07-26
///   删除，Profile 的语言绑定是「内容语言 → 打开哪个 Profile」的反向映射）。
///
/// * 用户开关 [enabled]（`lookup_chinese_script_variants`，默认关）关着时一律 false：
///   开发者要求默认只查原文字形，简繁互查由用户自己打开。
@visibleForTesting
bool lookupUsesChineseScriptVariants({
  required bool enabled,
  required String? lookupLanguage,
  required DictionarySelection filters,
}) {
  if (!enabled) return false;
  if (lookupLanguage != null && lookupLanguage.trim().isNotEmpty) {
    return isChineseLanguageTag(lookupLanguage);
  }
  return filters.hasChineseTermDictionary;
}

/// 主库开库后是否起入库后增强 worker（`AppModel._startLibraryEnrichment`）。生产恒为
/// true。
///
/// worker 逐条做真实文件 I/O 与 ffmpeg，登记成库上的后台工作；组件测试的 FakeAsync 推不动
/// 这些回调，tearDown 的关库会一直等。`test/flutter_test_config.dart` 在整个测试套件里把它
/// 关掉；测 worker 本身的用例直接建 `LibraryEnrichmentWorker`。只有测试写它。
bool debugLibraryEnrichmentWorkerEnabled = true;

/// 主库开库后是否起受管文件账本的跟随者 / 回收器（[ManagedFileKeeper]，第 3 批 D3）。生产
/// 恒为 true。
///
/// 它订阅表更新、挂防抖与对账定时器并做真实文件 I/O；组件测试的 FakeAsync 推不动，
/// `test/flutter_test_config.dart` 在整个测试套件里把它关掉；账本与回收器的行为由
/// `packages/fushi_engine/test/foundation/managed_file_keeper_test.dart` 直接建实例测。
/// 只有测试写它。
bool debugManagedFileKeeperEnabled = true;

/// TODO-1151：本地备份导入/恢复的全屏遮罩阶段。[validating] 选完文件后正在读取/校验
/// 备份并生成合并预览（DB 仍打开、可取消）——旧实现这段只有设置行 24px 小圈，大 zip
/// 校验/预览要数十秒无明显反馈；[running] 正在解压落盘（DB 已关、阻塞、请勿关闭）；
/// [done] 已结束（成功或失败），显示确认视图等用户点「立即重启」。
enum BackupImportPhase { validating, running, done, failed }

/// 一次「请打开首页『查词』tab」请求（[AppModel.homeDictionaryTabRequest] 的值）。
///
/// [seq] 每次请求自增，只作 edge 触发（ValueNotifier 按相等性去重，两次同意图的请求
/// 也必须各触发一次）；[focusSearch] 是调用方对搜索框的意图，见
/// [AppModel.requestHomeDictionaryTab]。
@immutable
class HomeDictionaryTabRequest {
  const HomeDictionaryTabRequest({
    required this.seq,
    required this.focusSearch,
  });

  final int seq;
  final bool focusSearch;

  @override
  bool operator ==(Object other) =>
      other is HomeDictionaryTabRequest &&
      other.seq == seq &&
      other.focusSearch == focusSearch;

  @override
  int get hashCode => Object.hash(seq, focusSearch);
}

/// 把 [service] 的偏好读取器接到 [prefs] 上：每次判定现读偏好缓存，不存副本。
///
/// [TexthookerService] 是没有 ref 的进程级单例；偏好随 Profile 走，切 Profile 时
/// [AppModel.refreshPrefCache] 只重载 [prefs] 的缓存，现读的读取器自动跟上，推进去
/// 的副本却会停在旧值（BUG-5891）。
void bindTexthookerPreferenceReaders(
  TexthookerService service,
  PreferencesRepository prefs,
) {
  service.foldProgressiveLinesReader = () => prefs.galHookFoldProgressiveLines;
}

/// A scoped model for parameters that affect the entire application.
/// RiverPod is used for global state management across multiple layers,
/// especially for preferences that persist across application restarts.
class AppModel
    with ChangeNotifier
    implements
        AudioProductionHost,
        ExternalStorageAccess,
        DictionaryServicesHost,
        AppUpdatesContext,
        DownloadCenterContext,
        DiscoveryContext,
        AudiobookSessionContext,
        MusicContext,
        BrowserExtensionContext,
        OnlineSourcesContext,
        StudyGoalHost,
        TrackingSeriesCardHost,
        AiringCalendarHost,
        OpGatesHost,
        AppAssistantHostContext,
        AppHostSelfUpdaterContext,
        LookupAudioHost,
        SyncHostContext,
        RestorePointActionsHost,
        MiningDestinationHost,
        ManualSyncPreflightHost,
        StateKeyListenable {
  /// Platform-specific service implementations, injected at construction.
  @override
  final PlatformServices platformServices;

  AppModel(this.platformServices);

  /// 转发偏好、主题与自己每一处状态的变化。
  @override
  bool listensTo(String key) => true;

  /// 不在偏好表里、变了由本模型广播的状态，读口都经这里：画面读到却没订会报错
  /// （`app_state_read_audit.dart`）。启动阶段的状态（初始化、开库失败）不经这里：页面只在
  /// 初始化完成后存在，它们换掉的是整个根界面。
  T _observed<T>(String name, T value) {
    assert(AppStateReadAudit.reportRead('$kAppModelStateKeyPrefix$name'));
    return value;
  }

  /// Test-only seam: wires the preferences + local-audio sub-managers directly,
  /// bypassing the heavy [initialise] platform-channel path, so unit tests can
  /// exercise local-audio config against a real [PreferencesRepository] +
  /// [LocalAudioManager] on an in-memory DB and a temp directory.
  ///
  /// Deliberately leaves [_database] uninitialized — tests using this seam must
  /// only exercise code paths that do not touch [_database].
  @visibleForTesting
  void wireLocalAudioForTesting({
    required PreferencesRepository prefsRepo,
    required Directory databaseDirectory,
  }) {
    // 经可覆写的 [wirePreferencesForTesting]：覆写了个别偏好 getter 的测试替身在那里把仓库
    // 包成自己的覆写版。
    wirePreferencesForTesting(prefsRepo);
    _databaseDirectory = databaseDirectory;
    // 初始化 late [_thumbnailsDirectory]：书架 / 视频卡渲染经 MediaSource
    // getOverrideThumbnailFilename 读它，未初始化会抛 LateInitializationError。测试里
    // 复用 databaseDirectory（存在且可写）即可，不读它的既有调用点不受影响。
    _thumbnailsDirectory = databaseDirectory;
    _localAudioSlot.replace(
      _ownerScope,
      () => LocalAudioManager(
        prefsRepo: prefsRepo,
        databaseDirectory: databaseDirectory,
      ),
    );
  }

  /// Test seam: inject an already-open database so widget tests can exercise
  /// schema builders (e.g. the sync/backup destination) that read [database]
  /// without running the full [initialise] path.
  @visibleForTesting
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) {
    // 与生产同一套生命周期：关库 / 重试 / dispose 都经这一代收尾（不建 SRS 存储）。
    // 同步接线：测试 seam 不 await。
    final DatabaseSession session = _beginDatabaseSession(
      db,
      'test',
      dictionaryRepository: dictionaryRepository,
    );
    _ownDatabaseCloseQuiescers(session);
  }

  /// Test seam：当前这一代的生命周期（断言「某个资源确实登记在这一代上」用）。
  @visibleForTesting
  DatabaseSession? get databaseSessionForTesting => _session;

  /// Test seam：标成「初始化已完成」（只接了数据库的测试要验证关库信号把它置回 false 时用）。
  /// 与生产同一条不变式「初始化完成 ⇒ 偏好已装载」（存储只读判据据此读偏好）：先
  /// [wirePreferencesForTesting]。
  @visibleForTesting
  void markInitialisedForTesting() => _isInitialised = true;

  /// Test seam：注入词典资源目录（测试走真实的词典引擎排期路径时用，目录下按词典名建子目录）。
  @visibleForTesting
  void wireDictionaryResourceDirectoryForTesting(Directory directory) {
    _dictionaryResourceDirectory = directory;
  }

  /// Test seam：注入已 `loadFromDb` 的偏好仓库（只接了数据库的页面测试要读 / 改偏好时用）。
  @visibleForTesting
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      _adoptLoadedPrefs(prefsRepo);

  /// Test seam：注入已载入偏好的主题（[themeNotifier]；生产由初始化路径建）。测试替身
  /// 覆写它，把要改的个别主题成员包进同库的 [ThemeNotifier] 子类。
  @visibleForTesting
  void wireThemeForTesting(ThemeNotifier theme) {
    themeNotifier = theme;
  }

  /// Test seam：书库根目录（[appDirectory]；生产由 [initialise] 定）。
  @visibleForTesting
  void wireAppDirectoryForTesting(Directory directory) {
    _appDirectory = directory;
  }

  /// Test seam：像 [initialise] 那样把偏好仓库的变更转发成本模型的通知（页面经
  /// `AppModelScope` / `appProvider.select` 靠它在偏好改动后重建）。只接了数据库 / 偏好的
  /// 页面测试要验证「别处改偏好 → 页面跟上」时调用。
  @visibleForTesting
  void forwardPreferenceChangesForTesting() =>
      prefsRepo.addListener(notifyListeners);

  /// Test seam：注入带假 Bangumi API 的 [MediaTrackingService]（控制通道 /
  /// 设置页测试不能打真网络）。与生产同一条路：登记在当前这一代上（先
  /// [wireDatabaseForTesting]），同一代里已有的先收掉。
  @visibleForTesting
  void wireMediaTrackingServiceForTesting(MediaTrackingService service) {
    _mediaTrackingServiceSlot.replace(_ownerScope, () => service);
  }

  /// 7a 远程刮削：host 端需要一个刮削控制器代客户端搜候选 / 重刮。控制器归
  /// HomePage 持有并按偏好重建（它是唯一持 `VideoScrapeOperationGate` 的实例，
  /// host 不自造第二个协调器），HomePage 在 initState 登记、dispose 清除；未登记
  /// （弹窗词典 / 悬浮词典入口没有 HomePage）→ host 报「不支持远程刮削」。
  @override
  Future<VideoSourceScrapeTaskController?> Function()?
  videoScrapeControllerResolver;

  /// 视频刮削运行时（协调器 + 任务控制器 + 补刮调度器）。归 HomePage 持有，
  /// initState 登记、dispose 清除——与 [videoScrapeControllerResolver] 同一生命周期；
  /// 桌面控制通道（`fushi_cli video …`）经它拿待确认作品清单与控制器。null = 没有
  /// HomePage（弹窗词典 / 悬浮词典入口）。
  VideoScrapeRuntime? videoScrapeRuntime;

  /// 本机文件内容哈希（SHA-256）缓存：把有声书转录交给互联 host 时，客户端侧给待
  /// 上传音频算哈希、host 侧给库里候选音频算哈希，都按 `(路径, 大小, 修改时刻)` 复用，
  /// 同一文件不重算（见 `FileContentHashCache`）。
  ///
  /// 纯派生缓存（按绝对路径记，换设备 / 换数据位置后全部失效），落平台缓存根
  /// （[EngineStorageArea.contentHashCache]）：不进数据根，就不会被「更改数据位置」
  /// 整树搬走，也不在备份的打包范围里；系统 / 用户清缓存只意味着下次重算。
  @override
  late final FileContentHashCache contentHashCache = FileContentHashCache(
    locateStore: () async => File(
      (await AppPaths.areaDirectory(EngineStorageArea.contentHashCache)).path,
    ),
  );

  /// 互联域（F7 方案表第 10 项 [SyncHostAssembly]）：LAN 互联服务端装配、远程查词 / 挖词 / 历史、
  /// 互联「保存到」、游戏串流制卡与游戏库、同步冲突 / 删除确认弹窗与同步后刷新、浏览器扩展按配置
  /// 视图处理请求。进程级；依赖经 [SyncHostContext]（本类实现）现取。它的通知接到本类的全局广播
  /// （与拆分前同步落库后的重建时机一致）。Riverpod 侧经 [syncHostProvider] 取。
  @override
  late final SyncHostAssembly syncHost = createSyncHost()
    ..addListener(notifyListeners);

  /// 测试替身覆写点（同 [createPopupDictionaryEntry]）。
  @protected
  SyncHostAssembly createSyncHost() => SyncHostAssembly(this);

  /// Used for showing dialogs without needing to pass around a [BuildContext].
  @override
  GlobalKey<NavigatorState> get navigatorKey => _navigatorKey;
  late final GlobalKey<NavigatorState> _navigatorKey =
      GlobalKey<NavigatorState>();

  /// 主 [MaterialApp] 的 [ScaffoldMessenger] 钉一把全局 key（与 [navigatorKey] 同理）。
  ///
  /// 根 build 会整棵重挂 MaterialApp（界面语言切换的 locale `KeyedSubtree`、启动 /
  /// 迁移 / 备份导入分支切回主树）。没有 key 时 MaterialApp 内部的 messenger 随之
  /// dispose、新建一个空的：已经显示在 Scaffold 上的 SnackBar 留在原地（新 messenger
  /// 注册 Scaffold 时不清旧条），它的动画控制器却已被旧 messenger 销毁——提示条冻在
  /// 半透明的入场帧上、看着像压在界面底下，按钮再调旧 messenger 的
  /// `hideCurrentSnackBar` 直接 `Null check operator`，永远关不掉（反馈
  /// jmgMk1gHG2 / msySECp2Cy）。带 GlobalKey 的 messenger 在重挂时被 reparent，
  /// 状态与控制器原样保留。
  GlobalKey<ScaffoldMessengerState> get scaffoldMessengerKey =>
      _scaffoldMessengerKey;
  late final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();

  BuildContext? get _ctx => _navigatorKey.currentContext;

  /// Used to get the versioning metadata of the app. See [initialise].
  RouteObserver<PageRoute> get routeObserver => _routeObserver;
  final RouteObserver<PageRoute> _routeObserver = RouteObserver<PageRoute>();

  /// 进程级常驻服务的生命周期（F6 `ProcessLifetime`）：不握某一代连接、不随换库重建的
  /// 服务在创建处登记到这里（缓存字段用 [OwnedSlot]，`obtain(_processLifetime, …)`），
  /// [dispose] 统一逆序收尾。[dispose] 里现存的手写收尾清单是迁移前的存量，只减不增
  /// （`test/startup/app_model_dispose_ratchet_test.dart`）。
  final ProcessLifetime _processLifetime = ProcessLifetime(
    label: 'AppModel.process',
    onError: ErrorLogService.instance.log,
  );

  /// 当前这一代主库连接的生命周期（F6 `DatabaseSession`）：绑库资源一律在它上面
  /// 登记，换库只有一个动作 [_closeDatabaseSession]。null = 还没有任何初始化路径开过库
  /// （或测试 seam 刻意没接库）。关完的那一代留在这里直到下一代打开，经它取连接抛
  /// [DatabaseSessionClosedException]。
  DatabaseSession? _session;

  /// Persistent database (Drift/SQLite) of the current [_session].
  FushiDatabase get _database {
    final DatabaseSession? session = _session;
    if (session == null) {
      throw InvariantError('database requested before any init path opened it');
    }
    return session.database;
  }

  /// Whether [database] is safe to use. False before any init path has opened
  /// the DB (and while a test seam deliberately leaves it unset) and from the
  /// moment the session starts closing, so callers outside the init flow must
  /// gate [database] access on this.
  ///
  /// 与「懒建的绑库服务还能不能登记」是同一个条件（[DatabaseSession.isOpen]）：门闩为 true
  /// 时 `OwnedSlot.obtain` 一定不会因为这一代在关而抛，为 false 时调用方本来就不该再取。
  ///
  /// 它是装载状态（`@loadState`）：只当**库的**生命周期门用（换库窗口里不取 [database]、
  /// 不开新的库工作），每一处在 lint 账本里写明理由；不拿它门控偏好读取给默认值——偏好
  /// 直接读 [prefsRepo]（换库窗口里是上一代已装载的值）。
  @override
  @loadState
  bool get isDatabaseReady => _databaseSessionOpen;

  /// 这一代库会话还开着：[isDatabaseReady]（装载状态，lint 账本里逐处写理由）与
  /// [autoBackupDatabaseAvailable] 共用的那一个判据。后者读它而不读 [isDatabaseReady]，不占
  /// 偏好账本的 ready-check 额度（放行面只减不增）。
  bool get _databaseSessionOpen => _session?.isOpen ?? false;

  /// 打开新的一代：旧的一代必须已经关完（每条换库路径都先 [_closeDatabaseSession]）。
  /// 只在这里登记「每一代都有」的资源；其余绑库资源在各自创建处登记。
  ///
  /// [srs] 非 null 时同时建本代的 SRS 存储持有者（见 [_openSrsStorageHost]）：它先于
  /// 「关库前要等的写手」登记，于是在它们（SRS 同步等）收尾之后才关。
  Future<DatabaseSession> _openDatabaseSession(
    FushiDatabase database, {
    required String label,
    required ({bool isMainProcess, Future<void> Function()? beforePrimaryOpen})?
    srs,
  }) async {
    final DatabaseSession session = _beginDatabaseSession(database, label);
    if (srs != null) {
      await _openSrsStorageHost(
        session,
        isMainProcess: srs.isMainProcess,
        beforePrimaryOpen: srs.beforePrimaryOpen,
      );
    }
    _ownDatabaseCloseQuiescers(session);
    // 第 3 批 D2：`fushi-src://<来源>/<rel>` 与 `fushi-root://downloads/<rel>` 按这一代库
    // 的来源表与下载根偏好解析。
    final DatabaseRootsBinding databaseRoots = await bindDatabaseDefinedRoots(
      database,
    );
    session.onClosing(
      () => unawaited(databaseRoots.cancel()),
      label: 'databaseDefinedRoots',
    );
    return session;
  }

  /// [_openDatabaseSession] 的同步部分（测试 seam [wireDatabaseForTesting] 也走它）。
  ///
  /// 本代的词典仓库在这里随会话一起建（[dictionaryRepository] 是测试 seam 注入的替身）：
  /// 「会话开着」与「有词典仓库」是同一个状态，没有「库开了、仓库还没建」的窗口
  /// （BUG-5637）。仓库自己的数据由各初始化路径装载（装载前读抛）。
  DatabaseSession _beginDatabaseSession(
    FushiDatabase database,
    String label, {
    DictionaryRepository? dictionaryRepository,
  }) {
    final DatabaseSession? previous = _session;
    assert(
      previous == null || previous.isClosed,
      'a new database session was opened before the previous one closed',
    );
    final DatabaseSession session = DatabaseSession(
      database,
      label: 'DatabaseSession.$label',
      onError: ErrorLogService.instance.log,
    );
    _session = session;
    // 虚拟合集（BUG-5601）的写入口物化经现取的本代库落地；换代时登记里「虚拟 id → 上一代
    // 真合集 id」的物化记录随之作废（[VirtualCollectionRegistry.attachDatabase]）。
    VirtualCollectionRegistry.instance.attachDatabase(() => _database);
    // 互联服务不随库换代重启。它从库派生、跨请求存活的状态（已配对凭据快照、设备名、合集清单缓存、
    // 导出包、流票……）按连接身份自己失效（engine 的 library_generation.dart），不靠这一声；这一声
    // 只让已配对设备列表按新库重拉。第一代没有可重拉的东西。
    if (previous != null) {
      syncHost.syncServerController.databaseGenerationChanged();
      // 内置引擎 resume 的保留登记里，任务行 / 旧计划两类是上一代数据报的：作废它们，
      // 新一代重新报过之前登记不完整，宿主拒绝按旧集合剪枝 / 恢复。
      downloadCenter.startDataGeneration();
    }
    // 「连接要关了」的信号，每一代关闭开始时发一次，每条关库路径都一样（不在各路径里手写）：
    // * [isInitialised] 置 false——关库前要等的写手（[addDatabaseCloseQuiescer]）据此不开
    //   新一轮，只等在跑的一轮收尾；
    // * 关库通知（首页刷新、SRS 第四代迁移的「正在关」判据）。
    // 模型自身销毁（[dispose] → [DatabaseSession.detach]）不是关连接，这两件都不发生。
    session.onConnectionClosing(() {
      _isInitialised = false;
      databaseCloseNotifier.notifyListeners();
    }, label: 'databaseCloseSignal');
    // BUG-1569②：合集观察者是模块级全局，订阅的是这一代连接的表 + 未决防抖 Timer，
    // 它由 initialise / 同步模块门在本代内装上（可能装多次，也可能从没装）；撤是幂等的，
    // 所以每一代关闭开始时无条件撤一次，防抖到点后不会再对已关闭的库发查询。
    session.onClosing(
      uninstallCollectionsSyncWatcher,
      label: 'collectionsSyncWatcher',
    );
    // 媒体源偏好读的是「当前这一代连接」：引用随代登记，测试 seam 与生产同一处接上。
    _attachMediaSourceDatabase(session);
    _ownDictionaryRepository(
      session,
      () =>
          dictionaryRepository ??
          DictionaryRepository(
            session.database,
            onCacheRebuild: dictionaryLookup.requestEngineReschedule,
            // 查词历史在首帧之后才落进内存（主进程 deferHistory），到了让词典页重画。
            onHistoryLoaded: notifyListeners,
            isLowMemory: () => prefsRepo.lowMemoryMode,
          ),
    );
    // YouTube 在线视频元数据补取绑这一代连接：关闭开始时停掉在途补取并释放引用。
    session.onClosing(
      () => YoutubeMetadataBackfill.release(database),
      label: 'youtubeMetadataBackfill',
    );
    // 视频库行读缓存绑这一代连接：关闭开始时撤（停表级监听、关快照流）。
    session.onClosing(
      () => VideoLibraryProjection.release(database),
      label: 'videoLibraryProjection',
    );
    session.onClosing(
      () => MusicLibraryProjection.release(database),
      label: 'musicLibraryProjection',
    );
    // 存储占用快照里书 / 词典两类的测量由这一代连接的库表更新流负责失效（D4）。
    StorageUsageService.shared.trackLibraryChanges(database);
    session.onClosing(
      StorageUsageService.shared.untrackLibraryChanges,
      label: 'storageUsageTracking',
    );
    return session;
  }

  /// 由 Riverpod 侧子系统登记的写手（SRS 同步，[addDatabaseCloseQuiescer]）：AppModel 不持有
  /// 它们，登记表是进程级的；每一代**关连接前**逐个等它们收尾（[ReleasePhase.withConnection]：
  /// 模型自身销毁不关连接，也就不等它们）。
  void _ownDatabaseCloseQuiescers(DatabaseSession session) {
    session.own<List<Future<void> Function()>>(
      () => _databaseCloseQuiescers,
      (List<Future<void> Function()> quiescers) async {
        for (final Future<void> Function() quiesce
            in List<Future<void> Function()>.of(quiescers)) {
          try {
            await quiesce();
          } catch (e, stack) {
            ErrorLogService.instance.log(
              'AppModel.databaseCloseQuiescer',
              e,
              stack,
            );
          }
        }
      },
      label: 'databaseCloseQuiescers',
      phase: ReleasePhase.withConnection,
    );
  }

  /// 关掉当前这一代（幂等）。重试开库、关库、弹窗进程关库、无界面复习写入引擎交库全走
  /// 这里，不再各列各的清理清单（`test/startup/app_model_dispose_ratchet_test.dart` 守着
  /// 这几条路径里不再出现手写收尾）。
  Future<void> _closeDatabaseSession({Duration? drainTimeout}) async {
    await _session?.close(drainTimeout: drainTimeout);
  }

  /// 懒建的绑库服务登记在哪：有活着的一代就登记在它上面、随它收尾（它正在关时登记被拒）；
  /// 没有（还没开过库，或上一代已关完而下一代还没开）就登记在模型自己的生命周期上、随
  /// [dispose] 收尾。后一种情况下工厂里一读 [database] 就抛（没有可用的连接），建得出来的
  /// 只有不握连接的那几样（发现源注册表在偏好就绪前就要能建）和 [database] 被子类覆写的
  /// 模型；这样建出来的对象不会被带进之后打开的那一代——[OwnedSlot.obtain] 发现现有值不属于
  /// 所要的生命周期时先收掉再重建。
  ResourceScope get _ownerScope {
    final DatabaseSession? session = _session;
    return session == null || session.isClosed ? _processLifetime : session;
  }

  /// 本代主库的 v183 宿主文件步骤执行器（[_runHostSteps] 建，本代关闭时随之清空）。
  /// 只有主进程的开库路径建它：弹窗 / 悬浮词典进程不跑宿主步骤。执行器只持有库引用，
  /// 收尾无事可做。
  final OwnedSlot<HostStepRunner> _hostStepRunnerSlot =
      OwnedSlot<HostStepRunner>('hostSteps', (HostStepRunner _) {});

  /// 建本代的宿主步骤执行器并按序跑一遍。失败按各步骤声明的
  /// [HostStepFailurePolicy]：`abortStartup` 的失败与任何 [Error] 原样抛出、初始化
  /// 失败；`retryByConsumer` 的 [Exception] 被执行器隔离进 [HostStepReport.failed]，
  /// 这里记错误日志，该步骤的消费端按「步骤没完成」显示类型化的失败并经
  /// [_runHostStep] 重跑。
  Future<void> _runHostSteps(DatabaseSession session) async {
    final Directory animeDownloadsDirectory = await AppPaths.areaDirectory(
      AppStorageArea.animeDownloads,
    );
    final Directory platformSupportDirectory =
        await AppPaths.platformSupportRootDirectory();
    final HostStepRunner runner = _hostStepRunnerSlot.obtain(
      session,
      () => buildAppHostStepRunner(
        database: session.database,
        databaseDirectory: _databaseDirectory.path,
        platformSupportDirectory: platformSupportDirectory.path,
        legacyDownloadImport: downloadsFeature.orNull?.legacyDownloadImportStep(
          database: session.database,
          downloadCenter: downloadCenter,
          animeDownloadsDirectory: animeDownloadsDirectory,
        ),
      ),
    );
    final HostStepReport report = await session.whileOpen(runner.run());
    for (final HostStepFailure failure in report.failed) {
      ErrorLogService.instance.log(
        'AppModel.hostStep.${failure.step.id}',
        failure.error,
        failure.stackTrace,
      );
    }
    // `d2/layout_app` 刚把自选窗口图标搬进 `window_icons/`：启动早期（开库之前）按新落点
    // 读选择时文件还在旧处，这里按新落点重读并重设一次窗口图标。
    if (report.applied.contains(V183HostStepId.d2LayoutApp)) {
      unawaited(reloadAppIconAfterLayoutMove());
    }
  }

  /// 本代主库的入库后增强 worker（设计 §3.4：app 在服务装配处起，不挂页面）。只有主进程的
  /// 开库路径建它（[_startLibraryEnrichment]）；弹窗 / 悬浮词典进程不消费队列。随本代关闭
  /// 停下（在做的那一条是登记过的库后台工作，关库时被取消，下次起动复位成 `pending`）。
  late final OwnedSlot<LibraryEnrichmentWorker> _libraryEnrichmentSlot =
      OwnedSlot<LibraryEnrichmentWorker>(
        'libraryEnrichment',
        (LibraryEnrichmentWorker worker) => worker.stop(),
      );

  /// 封面等增强结果落库后书架怎么刷新：worker 写库行，书库读缓存（VideoLibraryProjection）
  /// 按书库日志增量带上，不另设完成流（test/media/video/video_cover_source_filter_test.dart）。
  void _startLibraryEnrichment(DatabaseSession session) {
    if (!debugLibraryEnrichmentWorkerEnabled) return;
    _libraryEnrichmentSlot.obtain(session, () {
      final LibraryEnrichmentWorker worker = createLibraryEnrichmentWorker(
        session.database,
        workerId: 'app',
      );
      return worker..start();
    });
  }

  /// 本代主库的受管文件账本跟随者 + 唯一回收器（第 3 批 D3，设计 §3.2）：排空属主写入时
  /// 在同一事务里入队的路径值（登记文件与引用）、删引用数归零的受管文件（封面 / 书目录 / 字幕副本 / 附加图）。只有主进程的
  /// 开库路径起它；弹窗 / 悬浮词典进程不回收（同一个库只要一个回收器）。随本代关闭停下。
  void _startManagedFileKeeper(DatabaseSession session) {
    if (!debugManagedFileKeeperEnabled) return;
    session.own<ManagedFileKeeper>(
      () {
        final ManagedFileKeeper keeper = ManagedFileKeeper(
          session.database,
          areas: kAppStorageAreas.managedAreas,
          replacedLibraryAt: () =>
              BackupRestoreService.libraryReplacedAt(_databaseDirectory.path),
        )..start();
        // 存储页的受管区域占用读这一代的账本（BUG-5818）。
        StorageUsageService.shared.attachManagedLedger(keeper.storageView);
        return keeper;
      },
      (ManagedFileKeeper keeper) {
        StorageUsageService.shared.detachManagedLedger(keeper.storageView);
        return keeper.stop();
      },
      label: 'ManagedFileKeeper',
    );
  }

  /// 单步重跑入口（各步骤消费端的「重试」）：已完成时只补收尾，失败原样抛。本进程
  /// 没有执行器（非主进程 / 测试 seam）时抛 [StateError]。
  Future<void> _runHostStep(V183HostStepId id) async {
    final HostStepRunner? runner = _hostStepRunnerSlot.valueOrNull;
    if (runner == null) {
      throw StateError('no host step runner in this process (${id.id})');
    }
    await runner.runStep(id);
  }

  /// 当前这一代（初始化路径上登记用）。没开过库时抛，与读 [_database] 同语义。
  DatabaseSession _requireSession() {
    final DatabaseSession? session = _session;
    if (session == null) {
      throw InvariantError('database session requested before any init path');
    }
    return session;
  }

  /// 偏好仓库变更转发成本模型通知：订阅的是这一代的仓库，本代关闭时撤。
  void _forwardPreferenceChanges(DatabaseSession session) {
    session.own<PreferencesRepository>(
      () => prefsRepo
        ..addListener(notifyListeners)
        // 只读偏好变了：把新的判据广播给别的 isolate 上的库连接。
        ..addListener(storageReadonly.refresh),
      (PreferencesRepository r) => r
        ..removeListener(notifyListeners)
        ..removeListener(storageReadonly.refresh),
      label: 'prefsRepo.listener',
    );
  }

  /// 主题变更转发：[themeNotifier] 绑的是这一代连接，本代关闭时撤订阅
  /// （notifier 对象本身由 [dispose] 销毁——页面可能还挂着它）。
  /// [_themeListenerAdded] 记的是「[themeNotifier] 这个 late 字段已由某条初始化路径赋值」，
  /// 撤订阅不改它：关库之后 [refreshSystemPalette] / [dispose] 仍要认得这个 notifier。
  void _forwardThemeChanges(DatabaseSession session) {
    session.own<ThemeNotifier>(
      () {
        _themeListenerAdded = true;
        return themeNotifier..addListener(notifyListeners);
      },
      (ThemeNotifier n) => n.removeListener(notifyListeners),
      label: 'themeNotifier.listener',
    );
  }

  /// 媒体源共享的数据库引用：本代关闭时只撤活跃连接（[MediaSource.detachDatabase]），
  /// 不再接受 SQL 与偏好写入/重载；已装载的偏好读快照归 [_mediaSourcePrefsSlot] 管，
  /// 与 [prefsRepo] 同寿命（[PrefsCore.dispose] 保证关库后缓存仍可读）。
  void _attachMediaSourceDatabase(DatabaseSession session) {
    session.own<FushiDatabase>(
      () {
        final FushiDatabase database = session.database;
        MediaSource.setDatabase(database);
        return database;
      },
      MediaSource.detachDatabase,
      label: 'MediaSource.setDatabase',
    );
  }

  /// 媒体服务器请求漏斗的自动换线路（拍板台 design-media-server-failover-transport）：按
  /// 服务器共享、单飞，写回走这一代的连接。全局装配点只有一个槽位：本代关闭时卸掉（只卸
  /// 仍是自己装的那份），下一代重新装。
  void _installMediaServerRouteFailover(DatabaseSession session) {
    session.own<MediaServerRouteFailover>(
      () {
        final MediaServerRouteFailover failover =
            mediaServerRouteFailoverForRepository(
              () => SyncRepository(session.database),
            );
        MediaServerRouteFailover.install(failover);
        return failover;
      },
      (MediaServerRouteFailover failover) {
        if (identical(MediaServerRouteFailover.instance, failover)) {
          MediaServerRouteFailover.install(null);
        }
      },
      label: 'MediaServerRouteFailover.install',
    );
  }

  /// 词典仓库：本代关闭时先把 Dart 侧排队的元数据写入与查词历史排空进 Drift，再注销它的
  /// 退出 flush 并丢弃（下一代按新连接重建）。查词历史是 debounce 的可丢数据，写失败只记
  /// 日志，不否决关库（否则停在「已标记未初始化、连接却还开着」的半关态）。
  void _ownDictionaryRepository(
    DatabaseSession session,
    DictionaryRepository Function() create,
  ) {
    _dictRepoSlot.obtain(session, create);
  }

  /// 本代的词典仓库槽位：写入即登记到这一代，这一代收尾它时槽位同步清空（[OwnedSlot]）。
  late final OwnedSlot<DictionaryRepository> _dictRepoSlot =
      OwnedSlot<DictionaryRepository>('dictRepo', (
        DictionaryRepository repo,
      ) async {
        try {
          await repo.flushPendingWritesNow();
        } catch (e, stack) {
          ErrorLogService.instance.log('dictRepo.flush', e, stack);
        }
        repo.dispose();
      });

  /// 进程级 SRS 存储（`<数据库目录>/srs.db`，Rust 独占）。每条开主库的初始化路径各建一份；
  /// 第一次需要 SRS 时才真正打开（复习模块关着时从不打开）。关主库前先关它。
  SrsStorageHost get srsStorage {
    final SrsStorageHost? host = _srsStorageHost;
    if (host == null) {
      throw StateError('SRS storage requested before the database was opened');
    }
    return host;
  }

  /// 与主库并排的存储，跟连接同寿命（[ReleasePhase.withConnection]）：[DatabaseSession.close]
  /// 在本库名下的后台工作全部退出之后、关主库之前关它（覆盖恢复随后要换 / 删这个文件，
  /// POSIX 上删开着的库只是 unlink，连接还写旧 inode；主进程打开时的搬迁读的是主库连接）。
  /// 模型自身销毁（[DatabaseSession.detach]）不关连接，也就不动它。
  late final OwnedSlot<SrsStorageHost> _srsStorageHostSlot =
      OwnedSlot<SrsStorageHost>(
        'srsStorageHost',
        (SrsStorageHost host) => host.close(),
        phase: ReleasePhase.withConnection,
      );
  SrsStorageHost? get _srsStorageHost => _srsStorageHostSlot.valueOrNull;

  /// 建本代的 SRS 存储持有者。[isMainProcess] 为 false 时不搬迁旧库（见 [SrsStorageHost]）。
  /// [beforePrimaryOpen] 见 [SrsStorageHost]（主界面的引擎开主库前让无界面执行引擎交出主库，BUG-5542）。
  Future<void> _openSrsStorageHost(
    DatabaseSession session, {
    required bool isMainProcess,
    Future<void> Function()? beforePrimaryOpen,
  }) async {
    await useSrsTempDirectory();
    final SrsStorageHost host = _srsStorageHostSlot.obtain(session, () {
      final FushiDatabase database = session.database;
      return SrsStorageHost(
        dbDirectory: _databaseDirectory.path,
        isMainProcess: isMainProcess,
        legacyDatabase: () => database,
        beforePrimaryOpen: beforePrimaryOpen,
      );
    });
    if (host.isMainProcess) {
      bindSrsDirectoryRenamer(session.database, (
        Map<String, String> locations,
      ) async {
        // 即使模块已关闭也要搬已有的库；从未使用过复习的设备不为改名建库。
        final SrsStorage? storage = await host.acquireIfStored(
          moduleEnabled: false,
        );
        if (storage != null) {
          await srsRenameHostDirectories(storage.core, locations);
        }
      });
    }
  }

  /// 本进程复习笔记写入的执行方（BUG-5542，见 [SrsNoteWriter]）：只读打开复习库的 Android 辅助进程（`:popup` 查词窗 /
  /// 第二块屏面板）转交主进程执行，其余进程本地写。每次写入现选：装饰链可能先于本进程的初始化建好。
  @override
  late final SrsNoteWriter srsNoteWriter = SelectingSrsNoteWriter(
    _selectSrsNoteWriter,
  );

  SrsNoteWriter? _relaySrsNoteWriter;

  /// 在本进程的复习库上直接写；新卡落库后交给复习的自动重排（独立开关，默认关）。
  late final SrsNoteWriter _localSrsNoteWriter = LocalSrsNoteWriter(
    onMined: (SrsMiner miner, AnkiSettings settings, String deckName) {
      // 卡已经落库；正在退出就不再排队（漏掉的这次由下一批补上），不让制卡因此报失败。
      if (_processLifetime.isClosed) return;
      _srsAutoRepositionSlot
          .obtain(_processLifetime, _createSrsAutoReposition)
          .notifyMined(miner, settings, deckName);
    },
  );

  /// 到期时才按库现取制卡器，不握某一代连接，所以是进程级的。
  final OwnedSlot<SrsAutoRepositioner> _srsAutoRepositionSlot =
      OwnedSlot<SrsAutoRepositioner>(
        'srsAutoReposition',
        (SrsAutoRepositioner repositioner) => repositioner.dispose(),
      );

  SrsAutoRepositioner _createSrsAutoReposition() => SrsAutoRepositioner(
    resolveMiner: srsRelayMiner,
    isEnabled: () => prefsRepo.srsAutoReposition,
    onFailure: reportAutoRepositionFailure,
  );

  SrsNoteWriter _selectSrsNoteWriter() {
    final SrsStorageHost? host = _srsStorageHost;
    if (!Platform.isAndroid || host == null || host.isMainProcess) {
      return _localSrsNoteWriter;
    }
    return _relaySrsNoteWriter ??= RelaySrsNoteWriter(
      transport: srsWriteRelayForward,
      // 两个进程共用 app 的 cache 目录。
      spoolDirectory: () =>
          AppPaths.areaDirectory(AppStorageArea.srsWriteRelayTemp),
    );
  }

  /// 主进程执行辅助进程转交来的写入时用的制卡器（BUG-5542，`SrsWriteRelayHost`）：[profileUid] 那份配置的复习副本 +
  /// 辅助进程取定的 [destination]（它按自己的作品会话 / 激活配置算好，主进程照写，不另叠自己的作品会话）。等本实例
  /// 初始化完再取；复习不可用时 null；库在换代途中原样抛出代际异常。
  Future<SrsMiner?> srsRelayMiner(
    String profileUid,
    SrsMiningDestination destination,
  ) async {
    await _awaitInitialisedForSrsRelay();
    final SrsProfileStores Function()? reader = srsProfileStoresReader;
    if (reader == null || !moduleVisibility.isEnabled(ModuleId.srs)) {
      return null;
    }
    return reader().minerFor(
      profileUid: profileUid,
      destination: destination,
      fallbackRolloverHour: () => prefsRepo.statDayResetHour,
    );
  }

  /// 等 [initialise] / [initialiseForSrsWriteHost] 走完（主界面冷启动时转交的写入可能先到）；初始化失败时抛。
  Future<void> _awaitInitialisedForSrsRelay() async {
    final Completer<void> done = Completer<void>();
    void check() {
      if (done.isCompleted) return;
      if (_isInitialised) {
        done.complete();
      } else if (_initError != null) {
        done.completeError(
          StateError('app initialisation failed: $_initError'),
        );
      }
    }

    addListener(check);
    check();
    try {
      await done.future;
    } finally {
      removeListener(check);
    }
  }

  /// 无界面的复习写入执行引擎（Android 主进程里主界面不在时，由 `SrsWriteRelayService` 拉起，BUG-5542）的初始化：
  /// 只装执行转交写入要的几样——数据目录、主库（不接手主进程的恢复职责）、复习库（Primary：此刻进程里唯一的写者，
  /// 主界面的引擎开库之前会先让本引擎交出，见 [closeForSrsWriteHost]）、偏好。不装词典 / 主题 / 媒体源：载荷里的媒体
  /// 已由辅助进程冻结成字节。
  Future<void> initialiseForSrsWriteHost() async {
    if (_isInitialised) return;
    await _runInitialisation(_InitOutlet.srsWriteHost);
  }

  /// [initialiseForSrsWriteHost] 的装载步骤；失败由 [_runInitialisation] 交给初始化总出口。
  Future<void> _initialiseSrsWriteHostSteps() async {
    await _refuseWhileDataRootMoveUnfinished();
    await _prepareRuntimeDirectories();
    await _openDatabaseSession(
      FushiDatabase.open(
        _databaseDirectory.path,
        access: StorageWriteAccess.gated(_installedStorageReadonly),
        hostContext: AppDatabaseHostContexts.live,
        isMainProcess: false,
      ),
      label: 'srsWriteHost',
      srs: (isMainProcess: true, beforePrimaryOpen: null),
    );
    final PreferencesRepository prefs = PreferencesRepository(_database);
    await prefs.loadFromDb();
    _adoptLoadedPrefs(prefs);
    _isInitialised = true;
    notifyListeners();
  }

  /// 无界面执行引擎交出主库（[initialiseForSrsWriteHost] 的反向）：关掉这一代（复习库在主库之前关）。
  Future<void> closeForSrsWriteHost() => _closeDatabaseSession();

  /// 备份导出要读的本机 SRS 存储：复习模块开着时照常打开；模块关着时只在本机有复习库文件（新代 `srs4.db`
  /// 或协议 3 的 `srs.db`，[SrsStorageHost.hasStoredLibrary]）时打开——数据在就得能随备份走，没用过复习的设备
  /// 不凭空建库。返回 null = 本机没有复习库（SRS 若还在主库老表里，由主库副本按老形态带走）。
  Future<SrsStorage?> srsStorageForBackup() async {
    final SrsStorageHost? host = _srsStorageHost;
    if (host == null) return null;
    return host.acquireIfStored(
      moduleEnabled: moduleVisibility.isEnabled(ModuleId.srs),
    );
  }

  /// Theme management, extracted from AppModel for testability.
  @override
  late ThemeNotifier themeNotifier;
  bool _themeListenerAdded = false;

  /// 本进程**已装载**的偏好仓库；没装载完时为 null。
  ///
  /// 「偏好能不能读」只有这一个判据：字段只经 [_adoptLoadedPrefs] 赋值，而它只收
  /// 已装载（`core.requireLoaded()` 不抛）的仓库——三条初始化路径都是先建局部仓库、`await loadFromDb()` 完
  /// 再交出（与 `ServerPrefs.open` 同一形态），所以不存在「门已放行、缓存还没装载」的窗口。
  /// 只有 [prefsRepo] 读它（没装载就抛）；「偏好装载了没有」不对外暴露成可分支的值：
  /// 装载前会跑的代码（入站链接、根组件）一律等 [isInitialised] 的生命周期门。
  @loadState
  PreferencesRepository? _prefsRepo;

  /// 媒体源偏好读缓存槽位：与 [_prefsRepo] 同寿命（登记在 [_processLifetime] 上），
  /// 下一代经 [_adoptLoadedPrefs] 整体替换，[dispose] 时撤掉。
  final OwnedSlot<PrefsCore> _mediaSourcePrefsSlot = OwnedSlot<PrefsCore>(
    'mediaSourcePrefs',
    MediaSource.releasePreferences,
  );

  /// 唯一的赋值口：只收已装载的仓库（没装载就交出 = 门放行后一读就抛），先
  /// `await loadFromDb()`（或 `core.load()`）再交出。
  ///
  /// 偏好派生的进程缓存随偏好一起装好：快捷键注册表（[shortcutRegistry]）在这里同步装载，
  /// 所以「偏好可读、注册表还没装」这一态不存在（注册表装载前读就抛）。
  void _adoptLoadedPrefs(PreferencesRepository repo) {
    repo.core.requireLoaded();
    _prefsRepo = repo;
    _mediaSourcePrefsSlot.replace(_processLifetime, () {
      MediaSource.retainPreferences(repo.core, ownedBy: repo.usesDatabase);
      return repo.core;
    });
    // 分词 / 匹配长度的扫描窗口按当前查词语言取出厂值（[FushiDicts.scanLengthReader]）。
    repo.lookupLanguageReader = () => effectiveLookupLanguage();
    // 要用户自备凭据的游戏资料源现取这一代偏好（没填就不发请求）。
    GalgameSourceCredentials.current = repo;
    loadShortcutRegistry(shortcutRegistry, repo.core, defaultTargetPlatform);
  }

  /// 已装载的偏好仓库。没装载就读直接抛（不给默认值，也没有「装载了没有」可问）：偏好
  /// 只在初始化完成后的界面与服务里读，装载前会跑的入口（入站链接、根组件）等
  /// [isInitialised] 的生命周期门。按键订阅 / 快照替换事件 / [PrefMirror] 在
  /// `prefsRepo.core` 上，Riverpod 侧经 `prefsCoreProvider` / `prefProvider` 取。
  ///
  /// `@nonVirtual`：子类（含测试替身）不能另立「偏好可读」的判据，测试经
  /// [wirePreferencesForTesting] / [wireLocalAudioForTesting] 注入已装载的仓库。
  ///
  /// 换库窗口（旧一代在关、新一代还没装载完）里读到的是上一代已装载的值：那仍是用户的
  /// 设置、不是出厂值，新一代由 [_adoptLoadedPrefs] 整体替换；不在读取方按
  /// [isDatabaseReady] 改道给默认值。
  @override
  @nonVirtual
  PreferencesRepository get prefsRepo =>
      _prefsRepo ?? (throw PrefsNotLoadedError('偏好还没装载：偏好只在 AppModel 初始化完成后读'));

  /// 查词域（[DictionaryLookupService]）：本机 / 远端查词、词典引擎装载排期、远端词典
  /// 服务器可达性。进程级；依赖经 [DictionaryServicesHost]（本类实现）现取。Riverpod 侧经
  /// [dictionaryLookupProvider] 取。
  @override
  late final DictionaryLookupService dictionaryLookup = DictionaryLookupService(
    this,
    isDictionaryPopupProcess: () => popupDictionary.isDictionaryPopupProcess,
  );

  /// 词典维护域（[DictionaryMaintenanceService]）：导入、自动更新、重下、删除、格式升级，
  /// 以及下载 / 更新任务的互斥锁。Riverpod 侧经 [dictionaryMaintenanceProvider] 取。
  late final DictionaryMaintenanceService dictionaryMaintenance =
      DictionaryMaintenanceService(this, dictionaryLookup);

  /// 更新提醒域（[AppUpdatesHost]）：系统通知后端、更新中心、后台更新检查、安装心跳、
  /// 通知点击路由。进程级、懒；更新中心的投递服务随库会话换代（[_ownerScope]）。界面入口与
  /// 在线源探针表是这里接的线。Riverpod 侧经 [appUpdatesProvider] 取。
  @override
  late final AppUpdatesHost appUpdates = AppUpdatesHost(
    context: this,
    ownerScope: () => _ownerScope,
    probes: (UpdateFeedService feed) => onlineSourcesHost.updateProbes(feed),
    extensionKinds: () => onlineSourcesHost.extensionUpdateKinds,
    executableVersion: () => packageInfo.version,
    channel: () => appUpdateChannelOf(this),
    routes: AppUpdateNotificationRoutes(
      navigatorContext: () => navigatorKey.currentContext,
      bringMainWindowToFront:
          DesktopLookupService.instance.bringMainWindowToFront,
      openFeedbackTicket: openFeedbackTicket,
      openUpdatesCenter: openUpdatesCenter,
      openUpdateFeedEntry: openUpdateFeedEntry,
    ),
  );

  /// 下载中心域（[DownloadCenter]）：下载根、视频下载流水线运行时、内置 libtorrent 引擎、
  /// 下载后端落点 / 认领、互联代下载与借出引擎。进程级；依赖经 [DownloadCenterContext]
  /// （本类实现）现取，它的通知接到本模型的全局广播。Riverpod 侧经 [downloadCenterProvider] 取。
  @override
  late final DownloadCenter downloadCenter = createDownloadCenter()
    ..addListener(notifyListeners);

  /// 建 [downloadCenter] 的实例（测试替身覆写它，换成覆写了个别成员的子类）。
  @protected
  DownloadCenter createDownloadCenter() =>
      downloadsFeature.orNull?.createDownloadCenter(this) ??
      DownloadCenter(this);

  /// 发现域（[DiscoveryHost]）：发现源注册表与自配源写回口、BT 站管理、停用清单、发现直链
  /// 下载队列与落点、发现导入执行器、Audiobookshelf 共享协议层注册表。依赖经
  /// [DiscoveryContext]（本类实现）现取，它的通知接到本模型的全局广播。Riverpod 侧经
  /// [discoveryHostProvider] 取。
  @override
  late final DiscoveryHost discoveryHost = createDiscoveryHost()
    ..addListener(notifyListeners);

  /// 建 [discoveryHost] 的实例（测试替身覆写它，换成覆写了个别成员的子类）。
  @protected
  DiscoveryHost createDiscoveryHost() => DiscoveryHost(this);

  /// 在线源域（[OnlineSourcesHost]）：Mihon / LNReader 扩展宿主槽位与「在用」登记、共用的
  /// Mihon 运行时、按运行时分派的在线漫画书架服务、扩展后台更新检查。依赖经
  /// [OnlineSourcesContext]（本类实现）现取。Riverpod 侧经 [onlineSourcesHostProvider] 取。
  @override
  late final OnlineSourcesHost onlineSourcesHost = createOnlineSources();

  /// 建 [onlineSourcesHost] 的实例（测试替身覆写它，换成覆写了个别成员的子类）。
  @protected
  OnlineSourcesHost createOnlineSources() => OnlineSourcesHost(this);

  /// 浏览器扩展域（[BrowserExtensionHost]）：Fushi API server 生命周期、扩展端点核心、抓图
  /// 取词 OCR、网页视频沉浸桥、扩展弹窗主题变量与词典 CSS、扩展副本刷新与探活。依赖经
  /// [BrowserExtensionContext]（本类实现）现取。Riverpod 侧经 [browserExtensionHostProvider] 取。
  @override
  late final BrowserExtensionHost browserExtensionHost =
      createBrowserExtensionHost();

  /// 建 [browserExtensionHost] 的实例（测试替身覆写它，换成覆写了个别成员的子类）。
  @protected
  BrowserExtensionHost createBrowserExtensionHost() =>
      BrowserExtensionHost(this);

  /// 弹窗 / 悬浮词典入口域（[PopupDictionaryEntry]）：`:popup` 进程身份与热复用对账、弹窗写回
  /// 偏好的重读、「在弹窗里查这个词」路由、查词弹窗外观 / 词典 CSS 输入。进程级；它的通知
  /// 接到本模型的全局广播。Riverpod 侧经 [popupDictionaryEntryProvider] 取。
  @override
  late final PopupDictionaryEntry popupDictionary = createPopupDictionaryEntry()
    ..addListener(notifyListeners);

  /// 建 [popupDictionary] 的实例（测试替身覆写它，换成覆写了个别成员的子类）。
  @protected
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      PopupDictionaryEntry(this);

  @override
  bool get autoReadOnLookup => ReaderFushiSource.instance.autoReadOnLookup;

  @override
  SrsExtensionApi? get currentSrsExtensionApi => SrsAppHost.current;

  @override
  ResourceScope get ownerScope => _ownerScope;

  @override
  ResourceScope get processLifetime => _processLifetime;

  @override
  DatabaseSession? get currentDatabaseSession => _session;

  @override
  DatabaseSession requireDatabaseSession() => _requireSession();

  @override
  DownloadReleaseAudioHandOff releaseAudioHandOffFor(FushiDatabase db) =>
      (MediaSourceRow source, List<String> audio) =>
          adoptDownloadedReleaseAudio(
            db: db,
            intake: MusicAudioIntake(db),
            source: source,
            audioPaths: audio,
          );

  @override
  DownloadReleaseCompanionsRelocated releaseCompanionsRelocatedFor(
    FushiDatabase db,
  ) =>
      (List<String> movedFrom) => rescanMusicSourcesOfMovedFiles(
        db: db,
        movedFromPaths: movedFrom,
        rescan: (MediaSourceRow source) =>
            SourceLibraryScanner(db, transcribeAudiobook: null).scan(source),
      );

  /// Media history and search history, extracted for testability.
  @override
  late MediaHistoryRepository mediaHistoryRepo;

  /// 番剧/小说/漫画进度的可靠 Bangumi 同步入口。BUG-1647：它的仓库与重试定时器绑这一代
  /// 连接，随这一代收尾；同一代里替换（初始化路径、测试 seam）时先收旧的。
  late final OwnedSlot<MediaTrackingService> _mediaTrackingServiceSlot =
      OwnedSlot<MediaTrackingService>(
        'mediaTrackingService',
        (MediaTrackingService service) => service.dispose(),
      );
  MediaTrackingService? get _mediaTrackingService =>
      _mediaTrackingServiceSlot.valueOrNull;
  MediaTrackingService get mediaTrackingService =>
      _mediaTrackingServiceSlot.obtain(_ownerScope, _buildMediaTrackingService);

  @override
  void notifyMediaTrackingStatusChanged() =>
      _mediaTrackingService?.notifyStatusChanged();

  /// Installed tracking plugins (docs/specs/2026-11-10-tracking-plugins.md):
  /// packages, storage and credentials under
  /// `<database dir>/tracking_plugins/`, not in Drift. Created by
  /// [_startTrackingPlugins] in the main process; null before that and where
  /// [isTrackingPluginsAvailable] is false.
  TrackingPluginsHost? _trackingPlugins;
  TrackingPluginsHost? get trackingPlugins => _trackingPlugins;

  /// Creates the plugin host; the plugin list arriving (from
  /// [_installBundledTrackingPlugins]) and every later change re-apply the
  /// providers.
  void _startTrackingPlugins() {
    if (_trackingPlugins != null) return;
    final TrackingPluginsHost? host = _createTrackingPlugins();
    if (host == null) return;
    _trackingPlugins = host;
    host.changes.addListener(_applyTrackingProviders);
  }

  /// Installs the bundled plugins and moves the built-in Bangumi token into
  /// the plugin. The service was built without the built-in Bangumi on this
  /// path, so `bangumi` is served by the plugin as soon as it is registered
  /// and by nothing before. A moved token syncs at once.
  void _installBundledTrackingPlugins() {
    final TrackingPluginsHost? host = _trackingPlugins;
    if (host == null) return;
    unawaited(
      host
          .installBundled(
            preferences: prefsRepo,
            onError: (Object error, StackTrace stack) => ErrorLogService
                .instance
                .log('AppModel.startBundledTrackingPlugins', error, stack),
          )
          .then((bool tokenMoved) {
            if (tokenMoved) unawaited(_mediaTrackingService?.syncNow());
          }),
    );
  }

  TrackingPluginsHost? _createTrackingPlugins() {
    if (!isTrackingPluginsAvailable) return null;
    return trackingPluginFeature.required.createPluginsHost(
      rootDir: AppStorageArea.trackingPlugins.pathUnder(databaseDirectory.path),
      onAccountChanged: () => _mediaTrackingService?.notifyStatusChanged(),
    );
  }

  /// The sites besides Bangumi: one per enabled tracking plugin.
  List<TrackingProvider> _trackingExtraProviders() =>
      _trackingPlugins?.providers() ?? const <TrackingProvider>[];

  void _applyTrackingProviders() {
    _mediaTrackingService?.setExtraProviders(_trackingExtraProviders());
  }

  /// The one place the tracking service and its providers are assembled.
  MediaTrackingService _buildMediaTrackingService() => MediaTrackingService(
    repository: MediaTrackingRepository(_database),
    preferences: prefsRepo,
    userAgent: _mediaTrackingUserAgent,
    extraProviders: _trackingExtraProviders(),
    // The one platform decision: where tracking plugins run, the bundled
    // Bangumi plugin serves `bangumi` and the Dart provider is not built.
    builtInBangumi: !isBangumiServedByPlugin,
    trackingOn: () => isMediaTrackingOn,
    mangaReadProgress: (EpubBookRow book) =>
        mangaReadProgressOf(_database, book),
    bookLinkHints: (EpubBookRow book) async => bookLinkHintsOf(
      book,
      displayTitle: ReaderFushiSource.instance.overrideTitleForBookKey(
        book.bookKey,
      ),
    ),
    animeCrossIds: AnimeCrossIds(
      entryForAnidb: (int id) => _trackingAnimeIds.entryForAnidb(id),
      entriesForTmdbTv: (int id) => _trackingAnimeIds.entriesForTmdbTv(id),
      entriesForTvdb: (int id) => _trackingAnimeIds.entriesForTvdb(id),
      entriesForTmdbMovie: (int id) =>
          _trackingAnimeIds.entriesForTmdbMovie(id),
    ),
  );

  /// Offline anime id list for linking media server episodes. Created (and
  /// downloaded) only when an episode has no AniList / MAL id of its own.
  late final OwnedSlot<AnimeIdentityMapping> _trackingAnimeIdsSlot =
      OwnedSlot<AnimeIdentityMapping>(
        'trackingAnimeIds',
        (AnimeIdentityMapping mapping) => mapping.close(),
      );
  AnimeIdentityMapping get _trackingAnimeIds =>
      _trackingAnimeIdsSlot.obtain(_processLifetime, AnimeIdentityMapping.new);

  /// A manga's or PDF's read state changed (reader reached a chapter / volume
  /// end, or chapters were marked on the series page / by a Kavita refresh).
  /// Fire and forget: tracking never blocks or breaks reading.
  void reportPagedBookTrackingProgress(String bookKey) {
    if (!isMediaTrackingOn) return;
    unawaited(
      mediaTrackingService.recordPagedBookProgress(bookKey).catchError((
        Object error,
        StackTrace stack,
      ) {
        ErrorLogService.instance.log(
          'AppModel.reportPagedBookTrackingProgress',
          error,
          stack,
        );
      }),
    );
  }

  /// Finished / watched marks set by hand (shelf, video library, CLI / AI)
  /// reach media tracking through this; see [setBooksFinished] and
  /// [setVideosWatched]. Books are reported like a reader reaching the end;
  /// videos start a sync whose catch-up sends every linked video watched
  /// since the last one.
  late final LibraryFinishTracking libraryFinishTracking =
      LibraryFinishTracking(
        onBooksFinished: (List<String> bookKeys) async {
          for (final String bookKey in bookKeys) {
            reportPagedBookTrackingProgress(bookKey);
          }
        },
        onVideosWatched: (List<String> videoUids) async {
          if (!isMediaTrackingOn) return;
          unawaited(
            _reportVideosWatched(videoUids).then<void>(
              (_) {},
              onError: (Object error, StackTrace stack) {
                ErrorLogService.instance.log(
                  'AppModel.libraryFinishTracking',
                  error,
                  stack,
                );
              },
            ),
          );
        },
      );

  /// Videos marked watched by hand: a row added from a media server reports
  /// its server identity (asked from the server, as playing it to the end
  /// does: T1 F3, one identity per watched thing); then a sync, whose
  /// catch-up sends every linked local video. One row's server failing does
  /// not stop the others.
  Future<void> _reportVideosWatched(List<String> videoUids) async {
    final MediaTrackingService service = mediaTrackingService;
    for (final String uid in videoUids) {
      final VideoBookRow? row = await _database.getVideoBookByBookUid(uid);
      if (row == null ||
          !isMediaServerVideoPath(
            rootRegistry.tryResolveNullable(row.videoPath),
          )) {
        continue;
      }
      try {
        final RemoteAnimeEpisode? episode = await mediaServerTrackingEpisodeOf(
          row: row,
          loadConfigs: SyncRepository(_database).getMediaServers,
        );
        if (episode == null) continue;
        await service.recordRemoteVideoCompleted(episode, libraryBookUid: uid);
      } catch (error, stack) {
        ErrorLogService.instance.log(
          'AppModel.reportVideosWatched',
          error,
          stack,
        );
      }
    }
    await service.syncNow();
  }

  String _mediaTrackingAppVersion = 'unknown';
  String get _mediaTrackingUserAgent =>
      'hajisensai/Fushi/$_mediaTrackingAppVersion '
      '(https://fushi.moe)';

  /// 本代库会话的词典仓库（元数据、查词历史、查词缓存）。与本代 [DatabaseSession] 同生同灭：
  /// 会话一打开就建（三条初始化路径都在开会话之后第一件事建它，见
  /// [_ownDictionaryRepository]），关会话时丢弃。null = 没有开着的会话。
  @loadState
  DictionaryRepository? get _dictRepo => _dictRepoSlot.valueOrNull;

  /// 本代的词典仓库。没有开着的库会话就抛（BUG-5637：以前是 late 字段 + 一个没标记的
  /// 「就绪了没有」布尔，约 20 处读成值给空表 / 默认值）；仓库自己装载前读也抛
  /// （[DictionaryRepository] 的派生数据）。
  @override
  DictionaryRepository get dictRepo =>
      _dictRepo ??
      (throw PrefsNotLoadedError('词典仓库还没建：没有开着的库会话（AppModel 初始化前 / 关库后）'));

  /// **当前查词来源**的内容语言（BCP-47），决定查词卡里**词头**（`.expression`
  /// 与振假名）用哪条字体链。null = 未知 → 词头跟随弹窗的兜底链。
  ///
  /// 为什么词头不跟词典走：词头是**被查的那个词**，语言由用户正在读的东西决定，
  /// 不由哪本词典解释它决定——同一个词头在日文书里查和在中文书里查是两种字形。
  /// 释义区才跟词典语言（见 `dictionary_language_css.dart` 的分层）。
  ///
  /// 由各媒体页在进入/切换内容时写入（阅读器开书、视频页解析字幕语言、galgame
  /// 启动）；app 外查词（剪贴板/扩展）保持 null → 落到全局默认。
  String? currentLookupLanguage;

  /// 本次查词实际按哪种语言处理：[requested]（远端请求方声明的查词语言，非空时优先）→
  /// 查词来源语言 [currentLookupLanguage] → 全局默认内容语言；全空为 null（语言未知）。
  /// 本机发给对端的查词也带这个值（[_searchRemoteDictionary]），对端据此判是否中文。
  ///
  /// [prefs]：按哪份偏好取全局默认内容语言；null = App 当前生效的偏好。浏览器扩展所选
  /// 配置不是激活配置时传它的只读视图（反馈 biLEesNqWb）。
  @override
  String? effectiveLookupLanguage({
    String? requested,
    PreferencesRepository? prefs,
  }) => resolveContentLanguage(
    explicit: (requested?.trim().isNotEmpty ?? false)
        ? requested
        : currentLookupLanguage,
    globalDefault: prefs?.defaultContentLanguage ?? defaultContentLanguage,
  );

  /// 「按中文处理（简体 ↔ 繁體双向展开）」；[requested] 见 [effectiveLookupLanguage]。
  /// 本机查词传 null，替对端查词传对端声明的语言。判据本身在
  /// [lookupUsesChineseScriptVariants]：语言已知看语言，未知看启用词典里有没有中文词典。
  ///
  /// [filters]：按哪份词典过滤快照判「有没有中文词典」；null = [lookupSelection]
  /// （浏览器扩展所选非激活配置传它的 `lookupFilters`，与查词用的过滤同一份）。
  ///
  /// [requestedScriptVariants]：对端请求里带的**对端用户的开关**（`zhScriptVariants`），
  /// 非 null 时代替本机开关；null（本机查词 / 浏览器扩展 / 旧客户端）用 [prefs]（缺省
  /// 本机生效偏好）的开关。语言 / 词典判据一律在本机跑。
  @override
  bool lookupChineseSimpToTradFor(
    String? requested, {
    PreferencesRepository? prefs,
    DictionarySelection? filters,
    bool? requestedScriptVariants,
  }) {
    return lookupUsesChineseScriptVariants(
      enabled:
          requestedScriptVariants ??
          (prefs ?? prefsRepo).lookupChineseScriptVariants,
      lookupLanguage: effectiveLookupLanguage(
        requested: requested,
        prefs: prefs,
      ),
      // 与本机查词、弹窗投影同一份选择（[lookupSelection]）。
      filters: filters ?? lookupSelection,
    );
  }

  /// 本次查词的扫描窗口：[prefs]（缺省本机生效偏好）的手动设置值，没设按
  /// [effectiveLookupLanguage] 取出厂值（[FushiDicts.defaultScanLengthFor]：英语 32、
  /// 其余 16）。[requested] 同 [effectiveLookupLanguage]。
  @override
  int lookupScanLengthFor(String? requested, {PreferencesRepository? prefs}) =>
      (prefs ?? prefsRepo).lookupScanLengthFor(
        effectiveLookupLanguage(requested: requested, prefs: prefs),
      );

  /// 进入一个游戏时登记查词来源语言：[gameLanguage] 是游戏卡上声明的语言
  /// （`GalgameEntry.language`），未声明 / 不在库里落全局默认。hook 台词没有任何语言
  /// 声明可读，所以查词语言只能由本机按游戏条目决定——本机启动（库页 / 游戏首页）与
  /// host 开串流共用这一处；串流不接受接收端声明，也不沿用上一个媒体页留下的
  /// [currentLookupLanguage]。
  @override
  void enterGameLookupLanguage(String? gameLanguage) {
    currentLookupLanguage = resolveContentLanguage(
      explicit: gameLanguage,
      globalDefault: defaultContentLanguage,
    );
  }

  /// Extracted sub-managers.
  @override
  late final AudioController audioCtrl = AudioController();

  late final AnkiIntegration ankiIntegration = AnkiIntegration();

  /// 有声书会话域（[AudiobookSessionHost]）：进程级常驻有声书会话、后台听书、悬浮字幕开关与
  /// app 级悬浮字幕样式 / 窗口矩形。依赖经 [AudiobookSessionContext]（本类实现）现取，它的通知
  /// 接到本模型的全局广播。Riverpod 侧经 [audiobookHostProvider] 取。
  @override
  late final AudiobookSessionHost audiobookHost = createAudiobookHost()
    ..addListener(notifyListeners);

  /// 建 [audiobookHost] 的实例（测试替身覆写它，换成覆写了个别成员的子类）。
  @protected
  AudiobookSessionHost createAudiobookHost() => AudiobookSessionHost(this);

  @override
  ReaderSettings? get readerSettings => ReaderFushiSource.readerSettings;

  @override
  int get readerSkipActionSeconds =>
      ReaderFushiSource.instance.skipActionSeconds;

  @override
  bool get readerPauseOnLookup => ReaderFushiSource.instance.pauseOnLookup;

  @override
  bool get readerRestartSentenceAfterLookup =>
      ReaderFushiSource.instance.restartSentenceAfterLookup;

  /// 桌面悬浮字幕 / 音乐桌面歌词点词的查词路由（[AudiobookSessionContext] /
  /// [MusicContext] 共用）：Windows 优先弹 867 app 外全局查词覆盖窗（TODO-872，主窗最小化 /
  /// 被遮挡也看得见）；覆盖窗不可用才回落常驻主窗口的 in-app 查词宿主
  /// [FloatingLyricLookupHost]（main.dart 根 builder 挂载），不依赖进任何书（TODO-354 ①）。
  @override
  Future<void> routeFloatingLyricLookup(
    String text,
    int index,
    Rect? wordRect, {
    ModuleId? hostModule,
    VoidCallback? onShown,
  }) async {
    if (await tryFloatingLyricGlobalLookup(
      appModel: this,
      text: text,
      index: index,
      wordRect: wordRect,
      hostModule: hostModule,
    )) {
      // 全局查词卡确实弹出来了：关卡回调（onHidden）只对弹出过的卡触发。
      onShown?.call();
      return;
    }
    // requestLookup 对空白文本直接忽略、不会弹卡，也就不会有关卡回调。
    if (text.trim().isEmpty) return;
    onShown?.call();
    FloatingLyricLookupNotifier.instance.requestLookup(
      text,
      index,
      // 反馈 1Mwaro8UTC：与全局查词卡同口径（floating_lyric_lookup_routing），
      // 制卡例句取被点的这一整行。
      sentence: text,
      hostModule: hostModule,
    );
  }

  @override
  Future<AudiobookLaunchResult> resolveAudiobookSessionStart(String bookKey) =>
      newAudiobookSessionLauncher().resolve(bookKey);

  /// 音乐域（[MusicHost]）：音乐会话与伴随者、Apple Music 账号、在线音源插件、歌词、服务器曲目、
  /// 刮削 / MV / 响度扫描、音效与输出偏好。依赖经 [MusicContext]（本类实现）现取，它的通知接到
  /// 本模型的全局广播。Riverpod 侧经 [musicHostProvider] 取。
  @override
  late final MusicHost musicHost = createMusicHost()
    ..addListener(notifyListeners);

  /// 建 [musicHost] 的实例（测试替身覆写它，换成覆写了个别成员的子类）。
  @protected
  MusicHost createMusicHost() => MusicHost(this);

  @override
  Listenable get preferenceChanges => this;

  @override
  Future<Map<String, MusicServerBinding>> musicServerBindings() =>
      loadMusicServerBindings(this);

  @override
  void listenFloatingLyricLookupEnds({
    required VoidCallback onClosed,
    required VoidCallback onPauseDropped,
  }) {
    GlobalLookupController.instance.addHiddenListener(onClosed);
    FloatingLyricLookupNotifier.instance.lookupClosed.addListener(onClosed);
    FloatingLyricLookupNotifier.instance.lookupPauseDropped.addListener(
      onPauseDropped,
    );
  }

  /// 本机此刻能装 / 能共享插件包的插件体系（互联「来源共享」用）：音乐插件看合规门与
  /// 原生库（iOS 没有，经互联中继用对端的插件）；追踪插件看管理器建没建（门同理）。
  @override
  List<SharedPluginStore> sourceSharePluginStoresOf() => <SharedPluginStore>[
    if (isMusicPluginSourcesAvailable)
      musicPluginFeature.required.sharedStore(musicHost.musicPluginManager),
    if (_trackingPlugins case final TrackingPluginsHost tracking)
      tracking.sharedStore,
  ];

  /// BUG-2097：新手引导推荐包（9.5 GB 整包）下载任务的所有权持有者。同样挂在
  /// [AppModel] 上：此前它活在向导页的 State 里，向导 `dispose()` 直接 cancel，
  /// 于是「点下载 → 走下一步 → 走完向导」就把下载静默掐断，而且没有任何地方还能
  /// 看到它。包目录惰性求值——本字段在 [appDirectory] 定下来之前就构造。
  late final RecommendedPackDownloadController
  recommendedPackDownloadController = RecommendedPackDownloadController(
    packDirectory: () =>
        Directory(AppStorageArea.recommendedPack.pathUnder(appDirectory.path)),
  );

  late FileExportManager _fileExportManager;

  /// 本地发音库域（方案表第 12 项 [LocalAudioManager]）：登记、库副本导入 / 回收、子来源偏好、
  /// 原生绑定。每次初始化（主进程 / `:popup`）按刚装载的偏好仓库在这一代上新建；调用方直接用
  /// 它的成员，本类不再转发。Riverpod 侧经 [localAudioProvider] 取。
  @override
  LocalAudioManager get localAudioManager => _localAudioSlot.valueOrNull!;

  /// 本地发音库管理器槽位：它握着这一代的偏好仓库，写入即登记到这一代、随这一代清空
  /// （[OwnedSlot]）；管理器本身没有要收尾的资源（BUG-5872）。
  final OwnedSlot<LocalAudioManager> _localAudioSlot =
      OwnedSlot<LocalAudioManager>('localAudio', (LocalAudioManager _) {});

  /// Android 原生 `TtsChannelHandler` 新挂上本引擎时重推本地音频库配置（BUG-3439，
  /// 见 [TtsChannel.onNativeHandlerAttached]）。管理器还没建好时什么也不做：
  /// `initialise()` 随后自己会绑定，那时原生 handler 已经在了。
  Future<void> rebindLocalAudioForNativeHandler() async {
    final LocalAudioManager? manager = _localAudioSlot.valueOrNull;
    if (manager == null) return;
    await manager.bindForNativeHandler();
  }

  /// Keyboard / gamepad shortcut bindings, persisted in preferences.
  final FushiShortcutRegistry shortcutRegistry = FushiShortcutRegistry();

  /// TODO-1375：媒体（阅读器 / 视频）是否打开的**可靠**通知源，供 main.dart 根
  /// builder 的壳层显隐门控订阅。根因：壳层过去直接读
  /// `isMediaOpen`（= `_currentMediaSource != null`）在 MaterialApp.builder 里求值，
  /// 靠 `ref.watch(appProvider)` 重建——但 [openMedia] / [closeMedia] 只改
  /// `_currentMediaSource` 却**从不** notifyListeners，于是退出阅读器后 builder 不重跑、
  /// sidebar 卡在上一次求值的 `null`（永久消失 → 设置 tab 失去唯一切换出口 → 困死）。
  /// 用这个独立 ValueNotifier 在 open/close 里精确 set，配合 ValueListenableBuilder，
  /// 退出媒体必然重建并恢复壳层（单一真值源 + 保证通知），且不触发全局根重建。
  /// 现在的消费方是桌面自绘标题栏（main.dart 根 builder：媒体打开时主导航 rail
  /// 被盖住，标题随之取消缩进）。
  final ValueNotifier<bool> mediaOpenNotifier = ValueNotifier<bool>(false);

  /// 宽屏主导航 rail 用户手动选的展开（true）/ 收起（false）；null = 没选过，
  /// 按窗口尺寸档走默认（见 `resolveAdaptiveNavLayout`）。首页 rail 与桌面自绘
  /// 标题栏（按 rail 宽缩进标题）都听它，偏好装载后在 [initialise] 里同步。
  final ValueNotifier<bool?> navRailExpandedNotifier = ValueNotifier<bool?>(
    null,
  );

  /// rail 顶部菜单钮：记住并立即应用新的展开态。
  Future<void> setNavRailExpanded(bool expanded) async {
    navRailExpandedNotifier.value = expanded;
    await prefsRepo.setNavRailExpanded(expanded);
  }

  /// Polls physical game controllers and dispatches them into the shortcut /
  /// focus pipeline on platforms where the Flutter engine does not deliver
  /// gameButton* key events (desktop). No-op on Android/iOS (native key events)
  /// and on desktops without an implemented input source.
  late final GamepadService gamepadService = GamepadService(
    navigatorKey: navigatorKey,
    registry: shortcutRegistry,
    // TODO-1113 P3: lets the pointer route keep the ring lit on a mouse DOWN that
    // carries focus to a target while focus navigation is enabled (hover/move
    // still hide it). Live-read so toggling the preference takes effect at once.
    focusNavigationEnabled: () => prefsRepo.experimentalFocusNavigationEnabled,
  );

  /// Resets the focus highlight to touch mode on every route push/pop so a ring
  /// lit by keyboard/gamepad navigation on one page is not carried onto the next
  /// (BUG-398). Wired into [MaterialApp.navigatorObservers] in main.dart. Same-
  /// route home-tab switches go through HomePage._selectTab, which calls the
  /// underlying [GamepadService.resetHighlightForScreenSwitch] directly.
  late final HighlightResetNavigatorObserver focusHighlightObserver =
      HighlightResetNavigatorObserver(
        gamepadService.resetHighlightForScreenSwitch,
      );

  Future<void> refreshSystemPalette() {
    if (!_themeListenerAdded) {
      return Future<void>.value();
    }
    return themeNotifier.refreshSystemPalette();
  }

  /// Used to get the versioning metadata of the app. See [initialise].
  @override
  PackageInfo get packageInfo => _packageInfo;
  late PackageInfo _packageInfo;

  /// Whether [initialise] has completed successfully.
  @override
  @loadState
  bool get isInitialised => _isInitialised;
  @loadState
  bool get _isInitialised => _initialisedFlag;
  set _isInitialised(bool value) {
    _initialisedFlag = value;
    // 只读判据含「初始化完成」这一项：变了就广播给别的 isolate 上的库连接。
    storageReadonly.refresh();
  }

  bool _initialisedFlag = false;

  /// 存储只读判据：进程级唯一来源（[StorageReadonlyAuthority]，全仓只在这里构造）。
  /// 主库连接在开库时向它登记（[StorageWriteAccess.gated]），别的 isolate 接上主库的
  /// 连接经端口继承；数据目录里的受管文件写入口、界面的预判（按钮置灰等）读的也是它
  /// （经 `database.writeGate`）。
  ///
  /// 判据 = 初始化已完成 ∧ 已迁移只读态：初始化期间的开库 / 迁移 / 整理照常写——
  /// 只读态从初始化完成起生效。
  late final StorageReadonlyAuthority storageReadonly =
      StorageReadonlyAuthority(() => _isInitialised && _migrationReadonlyPref);

  /// 开主库时用的只读判据（三条开主库的路径共用）：顺带把同一个判据装给数据目录里
  /// 受管文件的写入口（[ManagedFileWrites]）——库与受管文件同属一份数据、同一道门。
  StorageReadonlyAuthority get _installedStorageReadonly {
    ManagedFileWrites.install(storageReadonly);
    return storageReadonly;
  }

  /// 有界面的入口（主界面 [initialise]；查词弹窗 / 悬浮词典 / 第二块屏共用的
  /// [initialiseForDictionaryPopup]）开主库时用的判据：再把判据上的每一次写入拒绝接到
  /// 「已迁移只读」提示（[showStorageReadonlyRejections]）。无界面的复习写入引擎不接。
  ///
  /// 提示的订阅是进程级常驻的（不握某一代连接、换库不重建）：登记在 [_processLifetime]
  /// 上，[dispose] 统一收尾。
  StorageReadonlyAuthority get _storageReadonlyWithNotices {
    _storageReadonlyNoticesSlot.obtain(
      _processLifetime,
      () => showStorageReadonlyRejections(storageReadonly),
    );
    return _installedStorageReadonly;
  }

  late final OwnedSlot<StreamSubscription<StorageReadonlyException>>
  _storageReadonlyNoticesSlot =
      OwnedSlot<StreamSubscription<StorageReadonlyException>>(
        'storageReadonlyNotices',
        (StreamSubscription<StorageReadonlyException> notices) =>
            notices.cancel(),
      );

  /// 已迁移只读态的偏好（Fushi 迁移 P1-4，见 [MigrationReadonlyPref]）。只给
  /// [storageReadonly] 的判据读，且只在「初始化完成」一项为真之后（判据里短路在它
  /// 后面）：初始化完成的每条路径都先交出已装载的偏好（[_adoptLoadedPrefs]），所以这里
  /// 直接读 [prefsRepo]，没装载就抛——不存在「偏好没装载、当它不是只读」的默认分支。
  /// 别处一律读 [storageReadonly]。置位后本启动周期内：不自启互联/Yomitan 服务、
  /// 不跑自动同步与后台写手。
  ///
  /// **包名门**：该偏好会随迁移 core 批原样合并进 Fushi 的库，只有真正运行为
  /// 老包（`app.hibiki.reader`）时才生效——否则 Fushi 导入完成后会误锁自己。
  /// 顺序有意：先查偏好（测试夹具里 [packageInfo] 是未初始化的 late 字段，
  /// 偏好为 false 时短路，不触发 LateInitializationError）。
  bool get _migrationReadonlyPref =>
      MigrationReadonlyPref.read(prefsRepo) &&
      packageInfo.packageName == kHibikiPackageName;

  /// BUG-815: the currently-running [_initialiseOnce] future, or null when no
  /// init is in flight. [initialise] uses it to serialise concurrent callers so
  /// a second init can never race the first over the shared [_database] /
  /// repositories / [_isInitialised]. Cleared when the in-flight run completes.
  Future<void>? _initInFlight;

  /// 本实例走的初始化入口（[_runInitialisation] 进门即记；还没初始化时 null）。
  _InitOutlet? _initOutlet;

  /// 本实例是不是辅助进程的模型（`:popup` 查词进程、无界面复习写入宿主）：只读，不做一次性
  /// 数据改写（组合格式迁移等）。进程角色由初始化入口决定——库本身不记「谁开的」。还没初始化
  /// 的实例（测试直接建的模型）按主进程。
  bool get isAuxiliaryProcess => switch (_initOutlet) {
    _InitOutlet.dictionaryPopup || _InitOutlet.srsWriteHost => true,
    _InitOutlet.main || null => false,
  };

  /// Non-null if [initialise] threw; UI should display this instead of spinning.
  String? get initError => _initError;

  /// Theme (with the system palette) and UI language are loaded: true from
  /// that point of [initialiseForDictionaryPopup] (before dictionaries and
  /// language engines), and whenever [isInitialised]. Secondary processes that
  /// paint before initialisation finishes wait for this instead of painting
  /// the seed-colour fallback first.
  @loadState
  bool get isAppearanceReady => _appearanceReady || _isInitialised;
  bool _appearanceReady = false;
  String? _initError;

  /// Non-null when init was refused because the on-disk DB was created by a
  /// NEWER build of Fushi than this one (downgrade protection). The UI shows a
  /// dedicated "update your app" notice with NO retry button — retry would fail
  /// identically and this is not a transient error. The DB file is left intact.
  FushiDatabaseDowngradeException? get downgradeError => _downgradeError;
  FushiDatabaseDowngradeException? _downgradeError;

  /// Non-null when init failed because the database could NOT be opened even
  /// after the full WAL/sidecar recovery ladder (TODO-905) — i.e. the main
  /// `fushi.db` itself is corrupt, not just a stale `-wal`/`-shm`. The UI shows
  /// an actionable "restore a backup / clear data" notice; a plain Retry would
  /// loop forever (the very bug TODO-905 fixes), so recovery already ran inside
  /// the open path and a fresh open of the same corrupt file would fail again.
  FushiDatabaseUnrecoverableException? get unrecoverableDbError =>
      _unrecoverableDbError;
  FushiDatabaseUnrecoverableException? _unrecoverableDbError;

  /// 非 null 表示库的 schema 低于本版本能升级的下限（[kMinSupportedSchemaVersion]，
  /// 或目录里只有改名前的 `hibiki.db`）：迁移阶梯的那一段已删除，开库被拒、库文件
  /// 原样保留。UI 显专屏提示先装 [kLegacySchemaBridgeAppVersion] 打开一次再更新；
  /// 不给重试——重试会以同样的方式失败。
  UnsupportedLegacySchemaException? get legacySchemaError => _legacySchemaError;
  UnsupportedLegacySchemaException? _legacySchemaError;

  /// BUG-815：非 null 表示桌面**配置了自定义数据根、但本次启动它不可达**（休眠 / 掉线 /
  /// 拔出的盘）。UI 据此显「数据位置未响应」逃生屏（重试 / 显式用默认位置启动），而**不**
  /// 静默把空默认库当真数据显示。真实数据仍原封不动躺在 [DataRootUnavailableException.
  /// configuredPath]。DB 尚未打开（init 在 resolve-data-roots 步就抛出），故重试是干净重跑。
  DataRootUnavailableException? get dataRootUnavailable => _dataRootUnavailable;
  DataRootUnavailableException? _dataRootUnavailable;

  /// 降级屏 / 主库损坏屏「恢复更新前的数据」可选的还原点：本版本能打开的主库还原点，新的在前。
  List<RestorePoint> restorePointsForRollback() =>
      RestorePointStore(_databaseDirectory.path).compatibleMainDatabasePoints();

  /// 与 [point] 出自同一次更新、要一起换回的复习库还原点（没有 = 复习库不动）。
  RestorePoint? companionSrsRestorePoint(RestorePoint point) =>
      RestorePointStore(_databaseDirectory.path).companionSrsPoint(point);

  /// 把 [point] 里的库换回来：主库副本在就换主库（更新前还原点再带上同一次更新的复习库），
  /// 复习库副本在（操作前还原点）就换复习库。开库被拒 / 失败的专屏与还原点页「替换」都走这里：
  /// 先关复习库与主库连接（降级时 drift 的后台连接已经开着），再离线换文件；当前的库
  /// 另存为回滚前还原点。之后由调用方重启 app。换不了时抛出、文件不动（或由下次启动补完）。
  @override
  Future<void> rollbackToRestorePoint(RestorePoint point) async {
    final RestorePointStore store = RestorePointStore(_databaseDirectory.path);
    final bool hasMain =
        point.rawDatabasePath(RestorePointDatabase.fushi) != null;
    final bool hasSrs = point.rawDatabasePath(RestorePointDatabase.srs) != null;
    final RestorePoint? companion = hasMain && !hasSrs
        ? store.companionSrsPoint(point)
        : null;
    final List<RestorePointRollbackPlan> plans = <RestorePointRollbackPlan>[
      if (hasMain)
        RestorePointRollbackPlan(
          target: point,
          database: RestorePointDatabase.fushi,
        ),
      if (hasSrs)
        RestorePointRollbackPlan(
          target: point,
          database: RestorePointDatabase.srs,
        )
      else if (companion != null)
        RestorePointRollbackPlan(target: companion),
    ];
    if (plans.isEmpty) {
      throw StateError('restore point ${point.id} holds no database copy');
    }
    await swapDatabaseFiles<void>((DatabaseSwapLease _) async {
      await store.rollback(plans);
    });
  }

  /// 换掉 / 挪走库文件的流程（降级屏回滚、备份覆盖 / 合并导入、覆盖前快照合并、数据目录
  /// 迁移）在 app 层的**唯一**入口：关掉本进程这一代库（[closeDatabase]），再经 fushi_core 的
  /// [runDatabaseSwap] 持换库排他锁跑 [body]——别的进程（Android `:popup` /
  /// `:second_screen`）还开着库就先结束它们（[registerDatabaseHolderEviction]，主进程初始化时
  /// 登记），仍有连接开着时抛 [DatabaseSwapBusyException]，[body] 不跑、文件不动。之后由调用方
  /// 重启 app（本进程的库已关）。守卫 `test/build/database_swap_single_entry_guard_test.dart`。
  ///
  /// 关库失败（或超过 [closeTimeout]）只记日志、照常往下走：没关掉的连接本身占着开库共享锁，
  /// 换库会被拒（[DatabaseSwapBusyException]），文件不动——不会卡死，也不会在开着的库上换。
  @override
  Future<T> swapDatabaseFiles<T>(
    Future<T> Function(DatabaseSwapLease lease) body, {
    Duration? closeTimeout,
  }) async {
    try {
      final Future<void> closing = _closeDatabaseSession();
      await (closeTimeout == null ? closing : closing.timeout(closeTimeout));
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel.swapDatabaseFiles.close',
        e,
        stack,
      );
    }
    return runDatabaseSwap<T>(_databaseDirectory.path, body);
  }

  /// 设置页导出、控制通道导出、自动备份共用的备份服务构造：按树打包的内容由
  /// [BackupArchiveTree] 从存储区域登记表派生，复习库经 [srsStorageForBackup]。
  BackupService createBackupService() => BackupService(
    db: database,
    dbDirectory: databaseDirectory.path,
    appVersion: packageInfo.version,
    srsStorage: srsStorageForBackup,
  );

  /// 自动备份（定时还原点 + 操作前还原点）：进程级常驻，登记在 [_processLifetime] 上，随
  /// [dispose] 收尾；首页就绪后 [startAutoBackup] 起调度。
  late final OwnedSlot<AutoBackupController> _autoBackupSlot =
      OwnedSlot<AutoBackupController>('autoBackup', (
        AutoBackupController controller,
      ) {
        unregisterAutoBackupController(controller);
        controller.dispose();
      });

  @override
  AutoBackupController get autoBackup => _autoBackupSlot.obtain(
    _processLifetime,
    () => AutoBackupController(host: _AppAutoBackupHost(this)),
  );

  /// 首页就绪后调用（与更新检查同一时机）：起自动备份调度，并让不持有 AppModel 的流程
  /// （同步对比「用远端」、复习迁移任务）能拍操作前还原点。幂等。
  void startAutoBackup() {
    final AutoBackupController controller = autoBackup;
    controller.start();
    registerAutoBackupController(controller);
  }

  /// 写自动备份设置；改了之后立刻按新设置查一次到期（例如从「关」改成「每日」）。
  Future<void> setAutoBackupSettings(AutoBackupSettings settings) async {
    await writeAutoBackupSettings(prefsRepo.setPrefs, settings);
    notifyListeners();
    unawaited(autoBackup.checkNow());
  }

  /// Clears the error state and re-runs [initialise].
  Future<void> retryInitialise() async {
    // BUG-815: if an init started by main() is still IN FLIGHT — a slow cold
    // start that merely tripped the 20s loading watchdog, NOT a hang — do NOT
    // tear down / re-open the DB below. Closing [_database] out from under the
    // running init and spawning a SECOND concurrent init races them over the
    // shared _database / repositories / _isInitialised and surfaces as "all data
    // empty" on the home screen (mobile has no custom data root, so restarting —
    // a single clean init — restores everything). Await the in-flight attempt
    // instead: it completes (data appears) or sets _initError (whose own Retry
    // then runs cleanly, because [initialise]'s whenComplete has cleared
    // _initInFlight by that point).
    final Future<void>? inFlight = _initInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    // A previous attempt may have partially initialised resources: close that
    // generation (every DB-bound resource registered on it is released, in
    // reverse order) before re-running init.
    final DatabaseSession? previous = _session;
    if (previous != null && !previous.isClosed) {
      try {
        await dictRepo.flushPendingWritesNow();
      } on Exception catch (e, stack) {
        // Keep the old connection/repository alive if flushing fails; opening
        // another DB instance would abandon the uncommitted state.
        ErrorLogService.instance.log(
          'AppModel.retryInitialise.flush',
          e,
          stack,
        );
        _initError = '$e';
        notifyListeners();
        return;
      }
      try {
        await _closeDatabaseSession();
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'AppModel.retryInitialise.close',
          e,
          stack,
        );
      }
    }
    _initError = null;
    _downgradeError = null;
    _unrecoverableDbError = null;
    _legacySchemaError = null;
    _dataRootUnavailable = null;
    _isInitialised = false;
    notifyListeners();
    await initialise();
  }

  /// BUG-815：用户在「数据位置未响应」逃生屏点「仍用默认位置启动」时调用。置全局
  /// [AppPaths.forceDefaultRootForSession] 让本次进程用 `path_provider` 默认根打开
  /// （配置根不动、原盘数据一字节不动），再走常规 [retryInitialise]。仅本次有效：下次
  /// 启动重新探测配置根，盘醒了自动用回真实数据。绝不自动调用——只由用户显式点击触发。
  Future<void> retryInitialiseWithDefaultRoot() async {
    AppPaths.forceDefaultRootForSession = true;
    await retryInitialise();
  }

  /// Used for caching images and audio produced from media seeds.
  AppImageCacheManager get cacheManager =>
      _cacheManager ??= AppImageCacheManager();
  AppImageCacheManager? _cacheManager;

  /// Used to notify dictionary widgets to dictionary history additions.
  final ChangeNotifier dictionaryEntriesNotifier = ChangeNotifier();

  /// Used to notify dictionary widgets to dictionary import additions.
  final ChangeNotifier dictionarySearchAgainNotifier = ChangeNotifier();

  @override
  void requestDictionarySearchAgain() =>
      dictionarySearchAgainNotifier.notifyListeners();

  /// Used to notify dictionary widgets to dictionary menu changes.
  @override
  final ChangeNotifier dictionaryMenuNotifier = ChangeNotifier();

  /// For refreshing on dictionary result additions.
  void refreshDictionaryHistory() {
    dictionaryMenuNotifier.notifyListeners();
  }

  static final RegExp _punctuationRegex = lookupEdgePunctuationRegex;

  /// 剪贴板面板句子横幅整词高亮定位（BUG-773）：查词前 [normalizeLookupTerm] 用
  /// [_punctuationRegex] 剥掉 [rawQuery] 的句首标点/符号，引擎才从剥离串 0 位匹配、
  /// `bestLength` 以剥离串为坐标系。横幅显示原始句（含句首标点），故高亮起点须右移
  /// 这段被剥长度。委托 [leadingPunctuationStripUnits]（同一正则=单一真相），返回
  /// 句首被剥掉的 UTF-16 code unit 数。
  int lookupLeadingStripUnits(String rawQuery) =>
      leadingPunctuationStripUnits(rawQuery, _punctuationRegex);

  /// Used to notify toggling incognito. Updates the app logo to and from
  /// grayscale.
  final ChangeNotifier incognitoNotifier = ChangeNotifier();

  /// Notifies app to stop showing any screens.
  final ChangeNotifier databaseCloseNotifier = ChangeNotifier();

  /// TODO-959：桌面「数据存储位置」整目录迁移期间为 true。迁移会 [closeDatabase]
  /// （置 `_isInitialised=false`）以释放 Windows 文件锁，否则根 widget 会回退到裸
  /// loading 分支（近黑底 + 转圈，搬大库数秒~数分钟被误判死机）。该标志让根 widget 在
  /// loading 分支**之前**改显一个带「正在迁移数据，请勿关闭」文案 + 进度条的迁移遮罩。
  bool _dataRootMigrationActive = false;
  bool get dataRootMigrationActive =>
      _observed('dataRootMigrationActive', _dataRootMigrationActive);

  /// 启动时正在恢复上次中断的数据搬移（BUG-6371）：根组件显示「正在恢复」，不走加载看门狗。
  bool _dataRootRecoveryActive = false;
  bool get dataRootRecoveryActive =>
      _observed('dataRootRecoveryActive', _dataRootRecoveryActive);

  /// 迁移进度（跨盘复制时 (已复制文件数, 总文件数)）。同盘 rename 瞬时完成不产生进度，
  /// 此时保持 null → UI 显示不确定进度条。
  ({int copied, int total})? _dataRootMigrationProgress;
  ({int copied, int total})? get dataRootMigrationProgress =>
      _observed('dataRootMigrationProgress', _dataRootMigrationProgress);

  /// 迁移停在结果页时显示什么（null = 还在搬 / 没有迁移）：失败（TODO-1182），或成功但有要
  /// 用户看的事（旧位置还留着新写入的文件）。根 widget 在迁移遮罩上改显结果 + 重启按钮，不
  /// 立刻重启把内容冲掉。closeResources 已在搬移前关闭 DB（`_isInitialised=false`），本进程
  /// 无法原地恢复，故不撤遮罩（撤了会落到裸 loading）；由用户点「重启」。
  ///
  /// `hint` 是失败原因下面的建议，只有对这次失败真有用时才给：迁移已成功只是重启失败、
  /// Android 固定目标、撞名这几种，通用的「换个空文件夹」建议是错的。
  ({bool failed, String message, String? hint})? _dataRootMigrationResult;
  String? get dataRootMigrationFailure => _observed(
    'dataRootMigrationFailure',
    (_dataRootMigrationResult?.failed ?? false)
        ? _dataRootMigrationResult!.message
        : null,
  );
  String? get dataRootMigrationFailureHint =>
      _observed('dataRootMigrationFailureHint', _dataRootMigrationResult?.hint);
  String? get dataRootMigrationNotice => _observed(
    'dataRootMigrationNotice',
    (_dataRootMigrationResult?.failed ?? true)
        ? null
        : _dataRootMigrationResult!.message,
  );

  /// 迁移 / 恢复正写着数据的那一段在 [UninterruptibleTaskRegistry] 里的登记；停在结果或
  /// 失败页上就撤掉，那时退出不损失什么。
  final UninterruptibleTaskHold _dataRootMigrationTask =
      UninterruptibleTaskHold(UninterruptibleTaskKind.dataRootMigration);
  final UninterruptibleTaskHold _backupImportTask = UninterruptibleTaskHold(
    UninterruptibleTaskKind.backupRestore,
  );

  /// 进入迁移态：先于 [closeDatabase] 调用，确保「遮罩已上屏 → 关库 → 搬文件」的顺序，
  /// 这样根 widget 在 DB 关闭引发的 rebuild 里看到的是迁移遮罩而非裸 loading。
  void beginDataRootMigration() {
    _dataRootMigrationTask.begin();
    _dataRootMigrationActive = true;
    _dataRootMigrationProgress = null;
    _dataRootMigrationResult = null;
    notifyListeners();
  }

  /// 更新迁移进度（跨盘复制每完成一个文件调一次）。无副作用，仅刷进度条。
  void updateDataRootMigrationProgress(int copied, int total) {
    _dataRootMigrationProgress = (copied: copied, total: total);
    notifyListeners();
  }

  /// TODO-1182：迁移失败 → 切到失败态。**保持**遮罩激活（DB 已关，撤遮罩会落到裸 loading），
  /// 让根 widget 在同一遮罩上渲染「失败原因 + 建议 + 重启按钮」，确保用户醒目看到失败。
  void failDataRootMigration(String message, {String? hint}) {
    _dataRootMigrationTask.end();
    _dataRootMigrationActive = true;
    _dataRootMigrationProgress = null;
    _dataRootMigrationResult = (failed: true, message: message, hint: hint);
    notifyListeners();
  }

  /// 迁移成功、有 [notice] 要用户看：遮罩停在完成态，等用户点重启。
  void completeDataRootMigrationWithNotice(String notice) {
    _dataRootMigrationTask.end();
    _dataRootMigrationActive = true;
    _dataRootMigrationProgress = null;
    _dataRootMigrationResult = (failed: false, message: notice, hint: null);
    notifyListeners();
  }

  /// 退出迁移态。用户在失败视图点「重启」但重启不受支持时兜底回到（受限的）设置页。
  /// 成功路径会重启进程，不会执行到这里。
  void endDataRootMigration() {
    _dataRootMigrationTask.end();
    _dataRootMigrationActive = false;
    _dataRootMigrationProgress = null;
    _dataRootMigrationResult = null;
    notifyListeners();
  }

  /// TODO-1151：本地备份「导入/恢复」期间的全屏遮罩状态。导入同样会
  /// [closeDatabase]（释放数据库句柄以便整体替换 DB + 内容树），流程结束后必须
  /// 重启进程重新载入数据。旧实现只在设置行显示一个 24px 小圈、成功后延迟 500ms
  /// 直接 `exit(0)`，用户看到 app「突然消失」误以为失败。这里镜像 TODO-959 数据根
  /// 迁移的做法：进入导入态时把根 widget 切到明确的「正在导入备份，请勿关闭」遮罩，
  /// 完成后切到「导入完成 → 立即重启」确认视图，由用户点按（或后续可加倒计时）再退出。
  BackupImportPhase? _backupImportPhase;
  BackupImportPhase? get backupImportPhase =>
      _observed('backupImportPhase', _backupImportPhase);
  bool get backupImportActive =>
      _observed('backupImportActive', _backupImportPhase != null);

  /// BUG-2106：备份导入遮罩是否要**独占 app 根**（换根、卸载整棵子树含 Navigator）。
  ///
  /// 只有 [BackupImportPhase.running] / [BackupImportPhase.done] /
  /// [BackupImportPhase.failed] 才为真：这三个相位之前已 [closeDatabase]，页面若还挂着
  /// 就会去查已关闭的库，必须换根独占（且随后重启进程）。
  ///
  /// [BackupImportPhase.validating] **恒为假**：那一段只是读 zip + 生成合并预览，DB 仍
  /// 打开、可取消，换根却会把调用方路由连 Navigator 一起销毁 —— 引导向导因此被整段摧毁
  /// （进度丢失、`await Navigator.push` 的 future 永不完成、失败提示无处可弹 = 用户报的
  /// 「选完本地包就强制退出引导且没有任何提醒」）。该相位改由压在调用方页面之上的模态
  /// 路由承载，见 [buildBackupValidatingOverlayRoute]。
  bool get backupImportOwnsAppRoot =>
      _backupImportPhase != null &&
      _backupImportPhase != BackupImportPhase.validating;

  /// 导入完成/失败后展示在确认视图里的文案（成功提示或失败原因）。
  String? _backupImportMessage;
  String? get backupImportMessage =>
      _observed('backupImportMessage', _backupImportMessage);

  /// TODO-1183：备份导入的确定进度（0..1）。用 [ValueNotifier] 让**只有进度条**随每
  /// 4MB 落盘重建，而非每个 chunk 都 [notifyListeners] 触发整棵根 widget 重绘。
  final ValueNotifier<double> backupImportProgress = ValueNotifier<double>(0.0);

  /// 由 [BackupService.importBackupFiles] 的 onProgress 回调（在本 isolate 上被后台
  /// 解压 isolate 的 SendPort 消息驱动）。夹紧到 [0,1]。
  void reportBackupImportProgress(double fraction) {
    backupImportProgress.value = fraction.clamp(0.0, 1.0);
  }

  /// 本地备份「导出/创建」的所有权与进度。
  ///
  /// 导出**不** [closeDatabase]，app 全程可用，所以不像导入那样切全屏遮罩；但任务
  /// 必须挂在这里，而不是设置页那一行的 State 上 ——「本地备份」分区收起时整棵 rows
  /// 子树会从 widget tree 移除，State 随之 dispose，旧实现 createBackup 之后的
  /// `if (!mounted) return` 就把已经打完的 zip 连同分享/另存/成功提示一起丢掉，用户
  /// 看到的是「点一下折叠箭头，备份被取消了」。所有权挪到这里之后，折叠只是不再显示
  /// 进度，任务本身与 UI 生命周期无关。
  ///
  /// 锁按持有者凭据记（[BackupActivityGate]）：[beginBackupExport] 返回凭据，[endBackupExport]
  /// 只放自己的那把。
  final BackupActivityGate _backupActivity = BackupActivityGate();
  @override
  bool get backupExportActive =>
      _observed('backupExportActive', _backupActivity.exportActive);

  /// 打包阶段的确定进度（0..1）；null = 尚未进入打包。准备阶段（VACUUM INTO、按
  /// 分类裁剪行、枚举待打包文件）没有可分的量，UI 此时走不确定动画。与导入侧同理用
  /// [ValueNotifier]，让**只有进度条**随每个文件落盘重建，而不是整行重绘。
  final ValueNotifier<double?> backupExportProgress = ValueNotifier<double?>(
    null,
  );

  /// 拿导出锁：成功返回这次持有的凭据，已被别人持有返回 null（调用方按「已有备份在跑」处理）。
  Object? beginBackupExport() {
    final Object? token = _backupActivity.tryBeginExport();
    if (token == null) return null;
    backupExportProgress.value = null;
    notifyListeners();
    return token;
  }

  /// 由 [BackupService.createBackup] 的 onProgress 回调驱动（本 isolate 上被打包
  /// isolate 的 SendPort 消息触发）。夹紧到 [0,1]。
  void reportBackupExportProgress(double fraction) {
    backupExportProgress.value = fraction.clamp(0.0, 1.0);
  }

  /// 放导出锁：只有 [token] 是当前持有者才放。
  void endBackupExport(Object token) {
    if (!_backupActivity.endExport(token)) return;
    backupExportProgress.value = null;
    notifyListeners();
  }

  /// 开始一个会关库 / 换库的流程（备份导入、还原点替换 / 补回）；返回的回调结束它。持有期间
  /// 自动备份不开跑（[autoBackupDatabaseAvailable]）。调用方必须先在同一段同步代码里查过
  /// [backupExportActive]。
  @override
  void Function() beginRestoreFlow() => _backupActivity.beginRestoreFlow();

  /// 主库现在能不能拿来做定时备份：已初始化、没有导入 / 替换 / 补回 / 数据目录迁移在进行
  /// （遮罩没上、库没关）。
  bool get autoBackupDatabaseAvailable =>
      _databaseSessionOpen &&
      _backupImportPhase == null &&
      !_backupActivity.restoreFlowActive &&
      !_dataRootMigrationActive;

  /// TODO-1151：备份「读取/校验」阶段的作废 token。选完文件后 validate + previewMerge
  /// 会跑数十秒（后台 isolate，UI 不冻结但只有 24px 小圈）。进入 [beginBackupValidating]
  /// 时自增；用户点「取消」或开启新一轮校验会再自增作废旧 token——in-flight 的后台 isolate
  /// 结果回来时用 [isBackupValidatingCurrent] 判断是否仍是最新，陈旧结果**直接丢弃**（不吞
  /// 异常、不硬编码分支，纯 token 判定）。
  int _backupValidatingToken = 0;

  /// 进入「读取/校验备份 + 生成合并预览」的全屏遮罩（DB 仍打开，可取消）。返回本轮
  /// 校验 token；调用方在每个 await 后用 [isBackupValidatingCurrent] 校验后再消费结果。
  int beginBackupValidating() {
    _backupImportPhase = BackupImportPhase.validating;
    _backupImportMessage = null;
    backupImportProgress.value = 0.0;
    final int token = ++_backupValidatingToken;
    notifyListeners();
    return token;
  }

  /// 该 [token] 是否仍是最新校验轮（未被取消、未被新一轮校验取代）。
  bool isBackupValidatingCurrent(int token) => _backupValidatingToken == token;

  /// 用户在 validating 遮罩点「取消」：作废 in-flight token（后台结果回来即丢弃）并退出
  /// 遮罩回到正常 app 树（设置页）。仅在仍处于 validating 相位时生效（避免误清掉已进入
  /// running 的导入态）。
  void cancelBackupValidating() {
    if (_backupImportPhase != BackupImportPhase.validating) return;
    _backupValidatingToken++;
    _backupImportPhase = null;
    notifyListeners();
  }

  /// 校验成功、预览就绪：退出 validating 遮罩，切回正常 app 树，好在其上（经全局
  /// [navigatorKey]）弹确认对话框。不作废 token（调用方已确认本轮仍是最新）。
  void endBackupValidating() {
    if (_backupImportPhase != BackupImportPhase.validating) return;
    _backupImportPhase = null;
    notifyListeners();
  }

  /// 进入导入态：先于 [closeDatabase] 调用，确保「遮罩已上屏 → 关库 → 解压落盘」的
  /// 顺序，根 widget 在关库引发的 rebuild 里看到的是导入遮罩而非裸 loading。
  @override
  void beginBackupImport() {
    _backupImportTask.begin();
    _backupImportPhase = BackupImportPhase.running;
    _backupImportMessage = null;
    backupImportProgress.value = 0.0;
    notifyListeners();
  }

  /// 导入**成功**结束：切到确认视图（导入完成 → 立即重启），展示成功 [message]。
  /// DB 已关闭，必须重启才能重载数据。
  @override
  void completeBackupImport(String message) {
    _backupImportTask.end();
    _backupImportPhase = BackupImportPhase.done;
    _backupImportMessage = message;
    backupImportProgress.value = 1.0;
    notifyListeners();
  }

  /// 导入**失败**结束（如 OOM/损坏/异常）：切到确认视图并置 [BackupImportPhase.failed]，
  /// 让遮罩画红色错误图标 + 失败原因 [message]（根治「失败却显绿✓」，TODO-1183）。DB 已
  /// 关闭，仍必须重启回到可用状态，故失败也走同一「立即重启」出口。
  @override
  void failBackupImport(String message) {
    _backupImportTask.end();
    _backupImportPhase = BackupImportPhase.failed;
    _backupImportMessage = message;
    notifyListeners();
  }

  /// TODO-376：一次性「请打开首页『查词』tab」信号。值每请求一次自增（内容无关，
  /// 仅作 edge 触发）。桌面悬浮字幕条点词（reader 路由里 `_lookupFromFloatingLyric`）
  /// 这种**显式**查词手势，需要把主窗口从阅读器/任意 tab 切到查词 tab，让
  /// [HomeDictionaryPage] 挂载并消费 [DesktopLookupService.pendingText]。
  ///
  /// 这是显式导航原语：HomePage 监听本信号只切 tab，不监听 DesktopLookupService；
  /// pending 只由 HomeDictionaryPage 消费（tab 未挂载时排队），HomePage 根节点
  /// 依旧不消费查词请求。
  ///
  /// 值是 [HomeDictionaryTabRequest]：[HomeDictionaryTabRequest.seq] 每请求一次自增
  /// （内容无关，仅作 edge 触发），[HomeDictionaryTabRequest.focusSearch] 带调用方对
  /// 搜索框的意图（见 [requestHomeDictionaryTab]）。
  final ValueNotifier<HomeDictionaryTabRequest> homeDictionaryTabRequest =
      ValueNotifier<HomeDictionaryTabRequest>(
        const HomeDictionaryTabRequest(seq: 0, focusSearch: false),
      );

  /// 发一次「打开查词 tab」请求（桌面悬浮字幕点词等显式手势调）。
  ///
  /// [focusSearch]：是否顺带把用户送进搜索框。**携带待查词**的调用方（桌面取词 /
  /// 悬浮字幕点词 / 扩展回流）传 false——它们正要把 pending 的词填进去出词卡，此刻
  /// 抢焦点只会打断；**不取任何文本**的 app 外热键「置顶并打开查词页」传 true——用户
  /// 按它就是为了打字，页面弹出来还得先点一下搜索框等于热键只做了一半。
  void requestHomeDictionaryTab({bool focusSearch = false}) {
    homeDictionaryTabRequest.value = HomeDictionaryTabRequest(
      seq: homeDictionaryTabRequest.value.seq + 1,
      focusSearch: focusSearch,
    );
  }

  /// app 外来的显式查词（`fushi://lookup` 深链、`fushi_cli lookup`）的统一出口：
  /// 排队待查词，再请求打开查词 tab。
  ///
  /// 只排队不切 tab 时，词会一直挂在 [DesktopLookupService.pendingText] 上——唯一的
  /// 消费者 [HomeDictionaryPage] 不保活，用户不在查词 tab 上就什么都看不到（BUG-4117）。
  /// 唤前台由调用方负责（深链由原生层前置主窗，ctl 先调 `_focusMainWindowForCtl`）。
  ///
  /// [capturedContext]：应用外热键查词开了「抓取上下文」时切好的前后句（拍板台
  /// rf--UcsGta），查词页据此给高级制卡的句子分区；其它来源为 null。
  ///
  /// [advancedMining]：应用外查词覆盖窗点「高级制卡」转交过来的词条（拍板台
  /// rf--UcsGta-overlay），查词页渲染完结果后为它打开高级制卡对话框。
  void queueExternalLookup(
    String text, {
    CapturedSentenceContext? capturedContext,
    AdvancedMiningHandoff? advancedMining,
  }) {
    if (DesktopLookupService.instance.triggerLookup(
      text,
      capturedContext: capturedContext,
      advancedMining: advancedMining,
    )) {
      requestHomeDictionaryTab();
    }
  }

  /// TODO-935 E0：应用数据根的唯一入口快照（启动期 [AppPaths.resolve] 解析一次）。
  /// [temporaryDirectory] / [appDirectory] / [databaseDirectory] 都从它派生，
  /// 后续 E1/E2/E3 换根只动 [AppPaths]，不必再碰这三个 getter 各自的调用点。
  AppPaths get appPaths => _appPaths;
  late AppPaths _appPaths;

  /// These directories are prepared at startup in order to reduce redundancy
  /// in actual runtime.
  /// Directory where data that may be dumped is stored.
  @override
  Directory get temporaryDirectory => _temporaryDirectory;
  late Directory _temporaryDirectory;

  /// Directory where data may be persisted.
  @override
  Directory get appDirectory => _appDirectory;
  late Directory _appDirectory;

  /// Directory where database data is persisted.
  @override
  Directory get databaseDirectory => _databaseDirectory;
  late Directory _databaseDirectory;

  /// BUG-5570：本次冷启动的书库内容对账（[LibraryContentAudit.run]，后台 isolate、不挡启动）。
  /// 首页的「书库文件不见了」提示读现场前先等它（带超时）；启动还没走到对账时为 null。
  Future<LibraryContentAuditResult>? get libraryContentAudit =>
      _libraryContentAudit;
  Future<LibraryContentAuditResult>? _libraryContentAudit;

  /// Directory where database data is persisted.
  /// 磁盘上是否真装着名为 [name] 的词典（`dictionaryResourceDirectory/<name>/`）。
  ///
  /// BUG-1994：`dictionary_metadata` 行的存在性**不是**「已安装」的判据——旧的
  /// profile prune 会把已安装词典的行删掉。切 profile 回插时只信这个。
  ///
  /// 刻意**不**加「资源目录还没就绪就返回 false」的兜底：唯一调用方是
  /// [ProfileRepository.applyProfile]，四个入口全是用户操作（切换 / 导入覆盖 /
  /// 删除激活 profile 后回落），必在初始化之后。真要在初始化前被调到，`late` 抛
  /// 出来才是对的——静默返回 false =「判定成没装」= 不回插 = 正好重演本 bug 的
  /// 数据丢失，那是最不该选的失败模式。
  bool isDictionaryInstalledOnDisk(String name) => Directory(
    path.join(_dictionaryResourceDirectory.path, name),
  ).existsSync();

  /// 互联「配置文件」搬运用的 [ProfileRepository]。
  ///
  /// 与 `profileRepositoryProvider` 同构造参数（同一个 db + anki repo + 「词典装没装」
  /// 的磁盘判据）。host 侧回调是无 ref 的后台路径，拿不到 Riverpod 容器，故就地建一个
  /// —— [ProfileRepository] 本身不持状态、不持缓存，重复构造无副作用。
  @override
  ProfileRepository interconnectProfileRepository() => ProfileRepository(
    database,
    platformServices.createAnkiRepository(),
    isDictionaryInstalled: isDictionaryInstalledOnDisk,
    srsUserData: comboSrsUserData,
    comboMigrationBackupDirectory: comboMigrationBackupDirectory,
    normalizesCombos: !isAuxiliaryProcess,
  );

  /// 组合迁移定复习库归属（拍板台 design-srs-shared-library §4.2）：本机复习数据里 [uids] 中哪些有用户数据；
  /// null = 此刻判断不了（库打不开、主库里还有没搬过的旧复习表……），归属留到下次再定。判据见
  /// [SrsStorageHost.profileUidsWithUserData]。
  Future<Set<String>?> comboSrsUserData(List<String> uids) async {
    final SrsStorageHost? host = _srsStorageHost;
    if (host == null) return null;
    return host.profileUidsWithUserData(uids);
  }

  /// 组合迁移前的原快照备份目录（`<support>/combo_migration_backups/`）。
  static Future<Directory> comboMigrationBackupDirectory() =>
      AppPaths.areaDirectory(AppStorageArea.comboMigrationBackups);

  @override
  Directory get dictionaryResourceDirectory => _dictionaryResourceDirectory;
  late Directory _dictionaryResourceDirectory;

  /// Directory where browser cache data may be persisted.
  Directory get browserDirectory => _browserDirectory;
  late Directory _browserDirectory;

  /// Directory where media source thumbnails may be persisted.
  @override
  Directory get thumbnailsDirectory => _thumbnailsDirectory;
  late Directory _thumbnailsDirectory;

  /// Directory where media for export is stored for communication with
  /// third-party APIs.
  Directory get exportDirectory => _exportDirectory;
  late Directory _exportDirectory;

  /// Directory where the browser media source saves web archives for offline
  /// use.
  Directory get webArchiveDirectory => _webArchiveDirectory;
  late Directory _webArchiveDirectory;

  /// Directory where media for export is stored for communication with
  /// third-party APIs. Fallback for failure.
  Directory get alternateExportDirectory => _alternateExportDirectory;
  late Directory _alternateExportDirectory;

  /// Directory used as a working directory for dictionary imports.
  Directory get dictionaryImportWorkingDirectory =>
      _dictionaryImportWorkingDirectory;
  late Directory _dictionaryImportWorkingDirectory;

  /// Used to fetch a language by its locale tag with constant time performance.
  /// Initialised with [populateLanguages] at startup.
  late Map<String, Language> languages;

  /// Used to fetch an app locale by its locale tag with constant time
  /// performance. Initialised with [populateLocales] at startup.
  late Map<String, Locale> locales;

  /// Used to fetch a dictionary format by its unique key with constant time
  /// performance. Initialised with [populateDictionaryFormats] at startup.
  @override
  late Map<String, DictionaryFormat> dictionaryFormats;

  /// Used to fetch a media type by its unique key with constant time
  /// performance. Initialised with [populateMediaTypes] at startup.
  late Map<String, MediaType> mediaTypes;

  /// Used to fetch initialised fields by their unique key with constant
  /// time performance. Initialised with [populateEnhancements] at startup.
  late Map<String, Field> fields;

  /// Used to fetch initialised enhancements by their unique key with constant
  /// time performance. Initialised with [populateEnhancements] at startup.
  late Map<Field, Map<String, Enhancement>> enhancements;

  /// Used to fetch initialised actions by their unique key with constant
  /// time performance. Initialised with [populateQuickActions] at startup.
  late Map<String, QuickAction> quickActions;

  /// Used to fetch initialised sources by their unique key with constant
  /// time performance. Initialised with [populateMediaSources] at startup.
  late Map<MediaType, Map<String, MediaSource>> mediaSources;

  /// Maximum number of manual enhancements in a field.
  final int maximumFieldEnhancements = 5;

  /// Maximum number of quick actions.
  final int maximumQuickActions = 6;

  /// Maximum number of headwords in a returned dictionary result for
  /// performance purposes.
  final int defaultMaximumDictionaryTermsInResult = 10;

  // ── dictionary delegates (DictionaryRepository) ────────────────────

  /// 已装词典声明的词头语言（[Dictionary.effectiveSourceLanguage]，未声明为
  /// null）。系统语音兜底定语言用（`resolveSystemTtsLanguageTag` 第 3 级，
  /// BUG-3669）；词典仓库没装载就抛（不当成「没装词典」）。
  List<String?> get installedDictionarySourceLanguages =>
      installedDictionaryLanguages.values.toList();

  /// 已装词典：词典名 → 声明的词头语言（[Dictionary.effectiveSourceLanguage]，未声明为
  /// null）。单词音频 TTS 兜底按词条所在那本的词头语言定系统语音语言（`wordAudioTtsLanguageTagFor`，
  /// BUG-3669 / BUG-5946）；词典仓库没装载就抛（不当成「没装词典」）。
  ///
  /// 取此刻查词生效的那份词典（[lookupViewDictionaries]）：作品会话里词典的语言覆盖随作品
  /// 配置走，定语言要与查出这条词条的词典同一份（BUG-6006）。
  @override
  Map<String, String?> get installedDictionaryLanguages => <String, String?>{
    for (final Dictionary d in lookupViewDictionaries)
      d.name: d.effectiveSourceLanguage,
  };

  /// 宿主交给渲染方的词典可见性：此刻生效的词典选择（关掉的词典、汉字部分关掉的
  /// 词典），与本机查词同一份（[DictionaryRepository.lookupFilters]）。
  ///
  /// 本机新查询在引擎里就按它排除了；它是**一切**结果（含查词历史回放、对端 / 串流
  /// 结果这类不经引擎的）交给渲染方之前那一道过滤的入参
  /// （`DictionarySearchResult.popupJsonFor` / `visibleUnder`，释义 / 频率 / 音高 /
  /// 汉字条目一起摘）——渲染方（popup.js、原生卡片）自己不过滤。
  ///
  /// 打开的作品带着作品级配置时按那份配置的视图（与本机查词同一份过滤，反馈 r9SgiayKxa）。
  ///
  /// 词典仓库没装载就抛（[dictRepo]，BUG-5637）：不拿「什么都不藏」冒充一份选择——那会把
  /// 关掉的词典原样交给渲染方。
  DictionarySelection get lookupSelection =>
      WorkProfileScope.instance.lookupView?.lookupFilters ??
      dictRepo.lookupFilters;

  /// 弹窗呈现（折叠 / 展开）该看的词典列表：打开的作品带着作品级配置时是那份配置的视图，
  /// 否则是激活配置（与 [lookupSelection] 同一口径，反馈 r9SgiayKxa）。
  ///
  /// 词典仓库没装载就抛（BUG-5637），不给空表冒充「没装词典」。
  List<Dictionary> get lookupViewDictionaries =>
      WorkProfileScope.instance.lookupView?.dictionaries ??
      dictRepo.dictionaries;

  /// 见 [migrateAudioOnlyVideoBooksToMusic]。失败（原生库缺失、视频库正在清理刮削
  /// 资料）只记错误日志：数据原样保留，下次启动按同一判据重来。
  Future<void> _migrateLegacyDiscStreamRows() async {
    try {
      final LegacyDiscStreamMigrationReport report =
          await migrateLegacyDiscStreamRows(_database);
      if (report.candidates == 0) return;
      debugPrint(
        '[Fushi] legacy disc stream rows -> disc collections: '
        'reclaimed ${report.reclaimed}/${report.candidates}, '
        'discs ${report.discs}, memberships ${report.membershipsCarried}, '
        'unreadable ${report.unreadableRoots.length}',
      );
      if (report.discs > 0) notifyListeners();
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel.migrateLegacyDiscStreamRows',
        e,
        stack,
      );
    }
  }

  /// 开库后跑一次媒体服务器剧名合集的认领 + 清理（BUG-5601，
  /// [FushiDatabase.healRemoteSeriesCollections]），挂在本代库的后台工作上：换库 / 关库
  /// 会取消并等它退出。
  Future<void> _healRemoteSeriesCollections() async {
    final FushiDatabase db = _database;
    try {
      final int pruned = await db.runBackgroundWork<int>(
        'collections.healRemoteSeries',
        (DatabaseWorkToken _) => db.healRemoteSeriesCollections(),
      );
      if (pruned > 0) {
        debugPrint(
          '[Fushi] pruned $pruned unused media-server series collections',
        );
      }
    } catch (e, stack) {
      // 换库 / 关库取消的由 ErrorLogService 记进诊断段，不算错误；下次同步 / 开库再跑。
      ErrorLogService.instance.log(
        'AppModel.healRemoteSeriesCollections',
        e,
        stack,
      );
    }
  }

  Future<void> _migrateAudioOnlyVideosToMusic() async {
    try {
      final VideoAudioMigrationReport report =
          await migrateAudioOnlyVideoBooksToMusic(
            _database,
            intake: MusicAudioIntake(
              _database,
              fileExists: (String path) => File(path).existsSync(),
            ),
            fileExists: (String path) => File(path).existsSync(),
            // 带走旧视频管线生成过 / 用户选过的字幕（音乐库「生成日语字幕」同一份歌词库）。
            lyrics: musicHost.musicLyrics,
            subtitleJobsRoot: await defaultVideoSubtitleJobsRoot(),
            importedSubtitlesDir: await VideoStorage.subtitlesDir(),
          );
      if (report.candidates == 0) return;
      debugPrint(
        '[Fushi] audio-only videos -> music: migrated ${report.migrated}/'
        '${report.candidates}, play events ${report.playEventsWritten}, '
        'resume points ${report.resumePointsWritten}, '
        'subtitles ${report.subtitlesCarried}',
      );
      if (report.errors.isNotEmpty) {
        ErrorLogService.instance.log(
          'AppModel.migrateAudioOnlyVideosToMusic',
          StateError(
            '${report.leftInVideoLibrary} audio item(s) left in the video '
            'library; first scan error: ${report.errors.first}',
          ),
          StackTrace.current,
        );
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel.migrateAudioOnlyVideosToMusic',
        e,
        stack,
      );
    }
  }

  // ── audio & media streams (delegated to AudioController) ────────────

  /// Used to check whether or not the app is currently using a media source.
  @override
  bool get isMediaOpen => _currentMediaSource != null;

  /// Current active media source.
  MediaSource? get currentMediaSource => _currentMediaSource;
  MediaSource? _currentMediaSource;

  /// Current active media item.
  MediaItem? get currentMediaItem => _currentMediaItem;
  MediaItem? _currentMediaItem;

  /// The user's custom app-wide UI fonts, in the order they appear in the font
  /// library's `appUi` target — an ordered **fallback chain**, not a single
  /// face. Resolved and registered with the Flutter engine by [refreshAppFont];
  /// see [AppFontLoader.resolveAndLoadAll]. Empty means "no custom font", which
  /// hands the choice to the display language's system chain
  /// ([appUiFontChain]).
  List<String> _appFontFamilies = const <String>[];

  /// Primary app-chrome family = head of the resolved chain ([appFontChain]).
  /// Null keeps the platform default (non-CJK UI language with no custom font).
  String? get appFontFamily => appFontChain.isEmpty ? null : appFontChain.first;

  /// Everything after the primary family — feeds `TextStyle.fontFamilyFallback`.
  /// Null (not an empty list) when there is nothing to fall back to, so the
  /// style stays byte-identical to the pre-chain behaviour.
  List<String>? get appFontFallbacks {
    final List<String> chain = appFontChain;
    return chain.length > 1 ? chain.sublist(1) : null;
  }

  /// The full app-chrome font chain for the current display language, memoised
  /// on (locale, custom families) — [textStyle] is read on every theme rebuild,
  /// and rebuilding a dozen-entry chain each time is pure garbage.
  List<String> get appFontChain {
    final Locale uiLocale = appLocale;
    if (_cachedFontChainLocale == uiLocale &&
        identical(_cachedFontChainSource, _appFontFamilies)) {
      return _cachedFontChain;
    }
    _cachedFontChain = appUiFontChain(
      customFamilies: _appFontFamilies,
      locale: uiLocale,
      platform: defaultTargetPlatform,
    );
    _cachedFontChainLocale = uiLocale;
    _cachedFontChainSource = _appFontFamilies;
    return _cachedFontChain;
  }

  List<String> _cachedFontChain = const <String>[];
  Locale? _cachedFontChainLocale;
  List<String>? _cachedFontChainSource;

  /// The user's custom video-subtitle font family, or null to use the platform
  /// default (+ CJK fallback chain). Resolved/registered with the Flutter
  /// engine by [refreshAppFont] from the [FontTarget.videoSubtitle] target
  /// (TODO-864), independent of the app-wide UI font.
  String? _subtitleFontFamily;
  String? get subtitleFontFamily =>
      _observed('subtitleFontFamily', _subtitleFontFamily);

  /// [FontTarget.gameLookup] 在 **Flutter 侧**解析出的字体链（texthooker 页面等
  /// 游戏文本面用），由 [refreshAppFont] 注册进引擎。
  ///
  /// 与 native hook 浮窗同一个用户设置、两端各取所能：native 分层窗只吃第一条裸
  /// sfnt（`AppFontLoader.resolveForNativeOverlay`），Flutter 侧能解码 WOFF/WOFF2
  /// 且能整链缺字回退，所以这里走 `resolveAndLoadAll` 取全链。
  List<String> _gameLookupFontFamilies = const <String>[];

  /// 游戏文本字体链；空 = 用户没设，调用方退回主题默认（appUi 链）。
  List<String> get gameLookupFontFamilies =>
      _observed('gameLookupFontFamilies', _gameLookupFontFamilies);

  /// 把游戏文本字体链套到 [base] 上（texthooker 台词等）。
  ///
  /// 链为空（用户没为「游戏」设字体）时**原样返回**，让文本继续跟主题走——
  /// 不猜、不塞兜底 CJK 族：链首放一个 CJK face 会把西文排版一并接管，
  /// 与内容语言链同一条戒律（见 `content_font_chain.dart`）。
  TextStyle? applyGameTextFont(TextStyle? base) {
    if (base == null || _gameLookupFontFamilies.isEmpty) return base;
    return base.copyWith(
      fontFamily: _gameLookupFontFamilies.first,
      fontFamilyFallback: _gameLookupFontFamilies.skip(1).toList(),
    );
  }

  /// [FontTarget.srsCard] 原始字体列表（`[{name,path,enabled,...}]`），由
  /// [refreshAppFont] 刷新；卡面 WebView 用它生成 @font-face。
  List<Map<String, dynamic>> _srsCardFonts = const <Map<String, dynamic>>[];

  /// 复习卡片字体列表的不可变拷贝。
  List<Map<String, dynamic>> get srsCardFonts =>
      List<Map<String, dynamic>>.unmodifiable(<Map<String, dynamic>>[
        for (final Map<String, dynamic> row in _observed(
          'srsCardFonts',
          _srsCardFonts,
        ))
          Map<String, dynamic>.unmodifiable(row),
      ]);

  /// [FontTarget.srsCard] 整链解析并注册进引擎后的 family 名（供原生渲染）。
  List<String> _srsCardFontFamilies = const <String>[];
  List<String> get srsCardFontFamilies => List<String>.unmodifiable(
    _observed('srsCardFontFamilies', _srsCardFontFamilies),
  );

  /// Loads **all** enabled entries of the `appUiFonts` target as the app-wide UI
  /// font chain (registering each file with the Flutter engine via
  /// [AppFontLoader]) and rebuilds the theme. Falls back to the display
  /// language's system fonts when none is usable. Safe to call repeatedly — a
  /// no-op when the resolved chain is unchanged.
  Future<void> refreshAppFont() async {
    final ReaderSettings settings = ReaderSettings(_database);
    await settings.initialise();
    _warmFontFileHealth(settings);
    // TODO-049: 软件系统字体走独立的 appUiFonts 目标，与小说正文(customFonts)、
    // 词典字体相互独立。整张列表都进链（不再只取第一条），用户排第 2、3 位的字体
    // 才真正参与缺字回退。
    final List<String> families = await AppFontLoader.resolveAndLoadAll(
      settings.appUiFonts,
    );
    // TODO-864: 视频字幕字体走独立的 videoSubtitle 目标；复用同一次
    // refreshFromDb 一起解析。两个 target 都解析完再判是否 notify，否则
    // 只改字幕字体（appUi 未变）时 early-return 会吞掉刷新。
    // 字幕层自带 CJK 回退链（TODO-088）且与 mpv/libass 字号换算耦合（BUG-929），
    // 故仍取单个家族，不走链。
    final String? subtitleFamily = await AppFontLoader.resolveAndLoad(
      settings.videoSubtitleFonts,
    );
    // 游戏文本目标同样在这里解析：texthooker 页面（Flutter 层）此前只跟主题字体，
    // 用户在字体库里为「游戏」设的字体只作用于 native hook 浮窗，同一批台词在
    // app 内页面里不跟随——两个表面各说各话。整链解析，理由见
    // [_gameLookupFontFamilies]。
    final List<String> gameFamilies = await AppFontLoader.resolveAndLoadAll(
      settings.gameLookupFonts,
    );
    // 复习「Fushi 卡片」字体链：卡面是 WebView，这里保存原始列表供注入；同时
    // 整链注册进引擎，供将来原生渲染使用。
    final List<Map<String, dynamic>> srsCardFonts = <Map<String, dynamic>>[
      for (final Map<String, dynamic> row in settings.srsCardFonts)
        Map<String, dynamic>.of(row),
    ];
    final List<String> srsCardFamilies = await AppFontLoader.resolveAndLoadAll(
      srsCardFonts,
    );
    if (listEquals(families, _appFontFamilies) &&
        subtitleFamily == _subtitleFontFamily &&
        listEquals(gameFamilies, _gameLookupFontFamilies) &&
        listEquals(srsCardFamilies, _srsCardFontFamilies) &&
        jsonEncode(srsCardFonts) == jsonEncode(_srsCardFonts)) {
      return;
    }
    _appFontFamilies = families;
    _subtitleFontFamily = subtitleFamily;
    _gameLookupFontFamilies = gameFamilies;
    _srsCardFonts = srsCardFonts;
    _srsCardFontFamilies = srsCardFamilies;
    notifyListeners();
  }

  /// 后台把各用途引用的字体文件完整判定一遍（WOFF / WOFF2 在后台 isolate 解码校验）：
  /// 只进 WebView 的用途（正文、词典、悬浮字幕）不经 [AppFontLoader] 解码，这里补上，
  /// 让 CSS 生成器同步读到的 `FontFileHealth` 是完整结论。不阻塞首帧：判定变了会 bump
  /// `FontFileHealth.revision`，字体 CSS 的 memo 随之重建。
  void _warmFontFileHealth(ReaderSettings settings) {
    unawaited(
      FontFileHealth.warm(<String>[
        for (final FontTarget target in FontTarget.values)
          for (final Map<String, dynamic> font in settings.fontsForTarget(
            target,
          ))
            if (font['path'] case final String path) path,
      ]).catchError((Object e, StackTrace stack) {
        ErrorLogService.instance.log('AppModel.warmFontFileHealth', e, stack);
      }),
    );
  }

  /// Get the app-wide text style.
  ///
  /// The UI font follows the *display* language ([appLocale]), not the pinned
  /// Japanese reading language (直取 JapaneseLanguage.instance). With no user custom font,
  /// [fontFamily] is left null so the platform resolves the correct regional
  /// glyphs for the UI locale (e.g. Simplified-Chinese glyphs for `zh-CN`)
  /// instead of the Japanese kanji variants the old `NotoSansJP` + `ja`-locale
  /// pin forced on every Material platform. Japanese reader/dictionary content
  /// renders in WebView with its own CSS font, so it is unaffected by this
  /// app-chrome style.
  TextStyle get textStyle {
    final Locale uiLocale = appLocale;
    return TextStyle(
      fontFamily: appFontFamily,
      // 缺字回退链（[appUiFontChain]）：用户列表里剩下的字体 + 显示语言的系统
      // CJK 字体 + 其余 CJK 语言。没有它时，主字体缺字（典型如日文 face 上的
      // 简中「们/东」、中文 face 上的日文假名）会逐字掉进引擎默认 fallback，
      // 同一行里字形忽宽忽窄。
      fontFamilyFallback: appFontFallbacks,
      fontFeatures: const [FontFeature('liga', 0)],
      locale: uiLocale,
      textBaseline: _isIdeographicLocale(uiLocale)
          ? TextBaseline.ideographic
          : TextBaseline.alphabetic,
    );
  }

  /// CJK locales sit on the ideographic baseline; every other script uses the
  /// alphabetic baseline. Drives [textStyle]'s [TextStyle.textBaseline].
  static bool _isIdeographicLocale(Locale locale) {
    switch (locale.languageCode) {
      case 'ja':
      case 'zh':
      case 'ko':
        return true;
      default:
        return false;
    }
  }

  /// The app-wide [TextTheme]. [textStyle] carries the locale-aware font
  /// (fontFamily/fontFeatures/baseline); [FushiTypeScale] layers the editorial
  /// size/weight/line-height scale on top. Explicit sizes here survive the
  /// geometry merge `MaterialApp` performs, so this scale — not M3 defaults —
  /// is what renders.
  TextTheme get textTheme => FushiTypeScale.buildTextTheme(textStyle);

  /// Get the sentence to be used by the [SentenceField] upon card creation.
  FushiTextSelection getCurrentSentence() {
    if (isMediaOpen) {
      return _currentMediaSource!.currentSentence;
    } else {
      MediaType mediaType = mediaTypes.values
          .toList()[prefsRepo.currentHomeTabIndex];
      if (mediaType is DictionaryMediaType) {
        return FushiTextSelection(text: '');
      } else {
        return (_currentMediaSource ??
                (getCurrentSourceForMediaType(mediaType: mediaType)))
            .currentSentence;
      }
    }
  }

  FushiTextSelection getCurrentCueSentence() {
    if (isMediaOpen) {
      return _currentMediaSource!.currentCueSentence;
    } else {
      MediaType mediaType = mediaTypes.values
          .toList()[prefsRepo.currentHomeTabIndex];
      if (mediaType is DictionaryMediaType) {
        return FushiTextSelection(text: '');
      } else {
        return (_currentMediaSource ??
                (getCurrentSourceForMediaType(mediaType: mediaType)))
            .currentCueSentence;
      }
    }
  }

  /// This should all be refactored as part of [MediaItem] if possible. No
  /// reason to expose it here if not for card export functions. This is super
  /// cursed. Need to extract this to its own Provider at some point.

  /// Override color for the dictionary widget.
  Color? get overrideDictionaryColor => _overrideDictionaryColor;
  Color? _overrideDictionaryColor;

  /// Override theme for the dictionary widget.
  ThemeData? get overrideDictionaryTheme => _overrideDictionaryTheme;
  ThemeData? _overrideDictionaryTheme;

  /// Override color for the dictionary widget.
  void setOverrideDictionaryColor(Color? color) {
    _overrideDictionaryColor = color;
  }

  /// Override theme for the dictionary widget.
  void setOverrideDictionaryTheme(ThemeData? themeData) {
    _overrideDictionaryTheme = themeData;
  }

  /// Get the current media item for use in tracking history and generating
  /// media for card creation based on media progress.
  MediaItem? getCurrentMediaItem() {
    if (_currentMediaSource == null) {
      return null;
    } else {
      return _currentMediaItem;
    }
  }

  /// TODO-1077: reload the dictionary repository cache from the DB after an
  /// external, wholesale change to the `dictionary_metadata` table (a profile
  /// switch replaces the whole table). Rebuilds the in-memory cache, reloads the
  /// native FFI engine with the new dictionary set, and drops the stale search
  /// caches so the next lookup re-merges. Mirrors what `_onCacheRebuild` +
  /// `clearDictionaryResultsCache` do for the incremental per-mutation paths,
  /// but for the bulk "the whole table just changed underneath us" case.
  @override
  Future<void> reloadDictionariesFromDb() async {
    await dictRepo.loadFromDb();
    await dictionaryLookup.reloadEngine();
    dictRepo.clearDictionaryResultsCache();
    dictionarySearchAgainNotifier.notifyListeners();
  }

  /// 一个分区里本机词典的新相对顺序（只取真名与先后）。同分区的服务器托管词典由
  /// 仓库一起重编号（[DictionaryRepository.reorderDictionarySection]），不会因为只给
  /// 本机词典重编号而在查词序里漂移。[moved]：这次只挪了这一本（ctl `position`）。
  Future<void> updateDictionaryOrder(
    List<Dictionary> newDictionaries, {
    String? moved,
  }) async {
    // dictRepo.reorderDictionarySection persists the new order, fires
    // _onCacheRebuild (DictionaryLookupService.requestEngineReschedule → engine reload) and drops the
    // search result caches so the next lookup re-merges in the new order. We
    // still have to nudge any already-open lookup page to re-query — otherwise
    // its current result keeps the old order until it is reopened or the app
    // restarts. Mirrors the delete paths (BUG-355).
    await dictRepo.reorderDictionarySection(newDictionaries, moved: moved);
    dictionarySearchAgainNotifier.notifyListeners();
  }

  /// 词典管理页一次混排重编号：本机词典与服务器词典同一数轴，两张表同一事务落库
  /// （[DictionaryRepository.updateDictionaryOrder] 的 `remoteDictionaries`）。
  Future<void> updateMixedDictionaryOrder(
    List<Dictionary> newDictionaries,
    List<RemoteDictionary> remoteDictionaries,
  ) async {
    await dictRepo.updateDictionaryOrder(
      newDictionaries,
      remoteDictionaries: remoteDictionaries,
    );
    dictionarySearchAgainNotifier.notifyListeners();
  }

  /// 开关一本服务器词典（激活配置拥有的 hidden）。
  Future<void> setRemoteDictionaryHidden(
    RemoteDictionary dictionary,
    bool hidden,
  ) async {
    await dictRepo.setRemoteDictionaryHidden(dictionary, hidden);
    dictionarySearchAgainNotifier.notifyListeners();
  }

  /// 配对列表里每台 host（[HostIdentity.key]）的展示名：配对记下的
  /// 设备名，没有时用地址。词典管理页的来源标签与 host 提示用它。
  Future<Map<String, String>> remoteDictionaryHostNames() async {
    final Map<String, String> names = <String, String>{};
    final HostIdentityBook<FushiClientUrl> book = await SyncRepository(
      _database,
    ).getHostIdentityBook();
    for (final FushiClientUrl u in book.rows) {
      final String? id = book.identityOf(u)?.key;
      if (id == null) continue;
      final String? device = u.deviceName?.trim();
      if (device != null && device.isNotEmpty) {
        names[id] = device;
      } else {
        names.putIfAbsent(id, () => Uri.tryParse(u.url)?.host ?? u.url);
      }
    }
    return names;
  }

  /// 词典管理页「来源」条的数据：配对列表里每台**有目录行**的 host（含关掉「用它查
  /// 词典」的——卡片上要能把它打开），带全部目录行（各类型、含已缺席的）。按配对
  /// 列表里首次出现排。
  Future<List<RemoteDictionaryHostSource>> remoteDictionaryHostSources() async {
    final HostIdentityBook<FushiClientUrl> book = await SyncRepository(
      _database,
    ).getHostIdentityBook();
    final List<FushiClientUrl> urls = book.rows;
    final Map<String, List<RemoteDictionary>> catalogs =
        <String, List<RemoteDictionary>>{};
    for (final RemoteDictionaryMetaRow row
        in await _database.getAllRemoteDictionaryMetadata()) {
      catalogs
          .putIfAbsent(row.hostId, () => <RemoteDictionary>[])
          .add(RemoteDictionary.fromRow(row));
    }
    final Map<String, String> names = await remoteDictionaryHostNames();
    final List<RemoteDictionaryHostSource> out = <RemoteDictionaryHostSource>[];
    final Set<String> seen = <String>{};
    for (final FushiClientUrl u in urls) {
      final String? id = book.identityOf(u)?.key;
      if (id == null || !seen.add(id)) continue;
      final List<RemoteDictionary>? catalog = catalogs[id];
      if (catalog == null || catalog.isEmpty) continue;
      out.add(
        RemoteDictionaryHostSource(
          hostId: id,
          name: names[id] ?? id,
          lookupEnabled: urls.any(
            (FushiClientUrl c) =>
                book.identityOf(c)?.key == id && c.lookupEnabled,
          ),
          catalog: List<RemoteDictionary>.unmodifiable(
            catalog..sort(RemoteDictionary.compareByOrder),
          ),
        ),
      );
    }
    return out;
  }

  /// 「用这台服务器查词典」（词典管理页来源卡片的开关）：与配对设置页同一个写入口
  /// （[applyInterconnectHostLookupIntent]）。写完立刻让词典仓库按新的 host 集合重读，
  /// [remoteLookupEnabled] 随之更新——不等目录服务对配对列表广播的异步跟随。
  Future<void> setRemoteDictionaryHostLookupEnabled(
    String hostId,
    bool enabled,
  ) async {
    await applyInterconnectHostLookupIntent(
      hostId: hostId,
      enabled: enabled,

      mutateUrls:
          (List<FushiClientUrl> Function(List<FushiClientUrl>) transform) =>
              SyncRepository(_database).updateFushiClientUrls(transform),
    );
    await dictRepo.reloadRemoteDictionaries();
  }

  /// 有没有服务器词典目录服务（主进程才有；弹窗进程没有，来源卡片不给刷新钮）。
  bool get canRefreshRemoteDictionaries => _remoteDictionaryCatalog != null;

  /// 只刷新一台 host 的服务器词典目录（来源卡片的刷新）；没有目录服务时什么也不做。
  Future<void> refreshRemoteDictionaryHost(String hostId) async {
    await _remoteDictionaryCatalog?.refreshHost(hostId);
  }

  /// 词典管理页「推送到 <服务器>」的候选 host：已配对、开着「用它查词典」的 host
  /// （[HostIdentity.key]）。
  Future<Set<String>> remoteDictionaryPushHostIds() async =>
      remoteDictionaryLookupHostIdsOf(
        await SyncRepository(_database).getHostIdentityBook(),
      );

  /// 按 host 推送 / 下载单本词典的服务（与目录服务同在主进程；弹窗进程没有 = null，
  /// 管理页不给这两个动作）。导入后走与同步一样的 [SyncHostAssembly.refreshAfterSyncRun]。
  ///
  /// 服务握着这一代的连接：随这一代丢弃（关库途中同样返回 null，不再新建）。
  DictionaryTransferService? get dictionaryTransferService =>
      !isDatabaseReady || _remoteDictionaryCatalog == null
      ? null
      : _dictionaryTransferServiceSlot.obtain(
          _ownerScope,
          () => DictionaryTransferService(
            db: database,
            dictionaryResourceRoot: dictionaryResourceDirectory,
            tempDir: temporaryDirectory,
            onPostRun: syncHost.refreshAfterSyncRun,
          ),
        );
  late final OwnedSlot<DictionaryTransferService>
  _dictionaryTransferServiceSlot = OwnedSlot<DictionaryTransferService>(
    'dictionaryTransferService',
    (DictionaryTransferService _) {},
  );

  /// 「汉字」分区的重排（混合词典只动汉字部分的位置），其余同 [updateDictionaryOrder]。
  Future<void> updateKanjiSectionOrder(List<Dictionary> newDictionaries) async {
    await dictRepo.updateKanjiSectionOrder(newDictionaries);
    dictionarySearchAgainNotifier.notifyListeners();
  }

  /// Populate maps for languages at startup to optimise performance.
  void populateLanguages() {
    /// A list of languages that the app will support at runtime.
    final List<Language> availableLanguages = List<Language>.unmodifiable([
      JapaneseLanguage.instance,
    ]);

    languages = Map<String, Language>.unmodifiable(
      Map<String, Language>.fromEntries(
        availableLanguages.map(
          (language) => MapEntry(language.locale.toLanguageTag(), language),
        ),
      ),
    );
  }

  /// Populate maps for locales at startup to optimise performance.
  void populateLocales() {
    /// A list of locales that the app will support at runtime. This is not
    /// related to supported target languages.
    final List<Locale> availableLocales = List<Locale>.unmodifiable([
      const Locale('en', 'US'),
      const Locale('zh', 'CN'),
      const Locale('zh', 'HK'),
      const Locale('ja'),
      const Locale('ko'),
      const Locale('es'),
      const Locale('fr'),
      const Locale('de'),
      const Locale('pt', 'BR'),
      const Locale('ru'),
      const Locale('vi'),
      const Locale('th'),
      const Locale('id'),
      const Locale('ar'),
      const Locale('nl'),
      const Locale('it'),
      const Locale('tr'),
    ]);

    locales = Map<String, Locale>.unmodifiable(
      Map<String, Locale>.fromEntries(
        availableLocales.map(
          (locale) => MapEntry(locale.toLanguageTag(), locale),
        ),
      ),
    );
  }

  /// Populate maps for media types at startup to optimise performance.
  void populateMediaTypes() {
    /// A list of media types that the app will support at runtime.
    final List<MediaType> availableMediaTypes = List<MediaType>.unmodifiable([
      ReaderMediaType.instance,
      DictionaryMediaType.instance,
    ]);

    mediaTypes = Map<String, MediaType>.unmodifiable(
      Map<String, MediaType>.fromEntries(
        availableMediaTypes.map(
          (mediaType) => MapEntry(mediaType.uniqueKey, mediaType),
        ),
      ),
    );
  }

  /// Populate maps for media sources at startup to optimise performance.
  void populateMediaSources() {
    /// A list of media sources that the app will support at runtime.
    final Map<MediaType, List<MediaSource>> availableMediaSources = {
      ReaderMediaType.instance: [
        ReaderFushiSource.instance,
        // PDF 阅读器 Phase 1：注册第二个 reader 源。书架/页头恒用第一个（默认源），PDF 行
        // 仅在打开时经 mediaSourceIdentifier='reader_pdf' 路由到本源、进 ReaderPdfPage。
        // 通用 init 循环按 mediaSources 遍历，自动接管本源初始化（偏好不用谁来刷：每个
        // 源都是连接上那份 PrefsCore 的视图）。
        ReaderPdfSource.instance,
        // 漫画 OCR P1：第三个 reader 源。format=='manga' 的行在打开时经
        // mediaSourceIdentifier='reader_manga' 路由到本源、进 MangaFushiPage。
        MangaFushiSource.instance,
      ],
      DictionaryMediaType.instance: [],
    };

    mediaSources = Map<MediaType, Map<String, MediaSource>>.unmodifiable(
      availableMediaSources.map(
        (type, sources) => MapEntry(
          type,
          Map<String, MediaSource>.unmodifiable(
            Map<String, MediaSource>.fromEntries(
              sources.map((source) => MapEntry(source.uniqueKey, source)),
            ),
          ),
        ),
      ),
    );
  }

  /// Populate maps for dictionary formats at startup to optimise performance.
  void populateDictionaryFormats() {
    /// A list of dictionary formats that the app will support at runtime.
    final List<DictionaryFormat> availableDictionaryFormats =
        List<DictionaryFormat>.unmodifiable([
          YomichanFormat.instance,
          MigakuFormat.instance,
          AbbyyLingvoFormat.instance,
          MdictFormat.instance,
        ]);

    dictionaryFormats = Map<String, DictionaryFormat>.unmodifiable(
      Map<String, DictionaryFormat>.fromEntries(
        availableDictionaryFormats.map(
          (dictionaryFormat) =>
              MapEntry(dictionaryFormat.uniqueKey, dictionaryFormat),
        ),
      ),
    );
  }

  /// Populate maps for fields at startup to optimise performance.
  void populateFields() {
    fields = Map<String, Field>.unmodifiable(
      Map<String, Field>.fromEntries(
        globalFields.map((field) => MapEntry(field.uniqueKey, field)),
      ),
    );
  }

  /// Populate maps for enhancements at startup to optimise performance.
  void populateEnhancements() {
    /// A list of enhancements that the app will support at runtime.
    final Map<Field, List<Enhancement>> availableEnhancements = {
      AudioField.instance: [
        ClearFieldEnhancement(field: AudioField.instance),
        LocalAudioEnhancement(field: AudioField.instance),
        PickAudioEnhancement(field: AudioField.instance),
        if (AudioRecorderEnhancement.isAvailable)
          AudioRecorderEnhancement(field: AudioField.instance),
      ],
      AudioSentenceField.instance: [
        ClearFieldEnhancement(field: AudioSentenceField.instance),
        PickAudioEnhancement(field: AudioSentenceField.instance),
        if (AudioRecorderEnhancement.isAvailable)
          AudioRecorderEnhancement(field: AudioSentenceField.instance),
      ],
      NotesField.instance: [
        ClearFieldEnhancement(field: NotesField.instance),
        OpenStashEnhancement(field: NotesField.instance),
        PopFromStashEnhancement(field: NotesField.instance),
        TextSegmentationEnhancement(field: NotesField.instance),
      ],
      ImageField.instance: [
        ClearFieldEnhancement(field: ImageField.instance),
        CropImageEnhancement(),
        PickImageEnhancement(),
        if (CameraEnhancement.isAvailable) CameraEnhancement(),
      ],
      MeaningField.instance: [
        ClearFieldEnhancement(field: MeaningField.instance),
        SentencePickerEnhancement(field: MeaningField.instance),
        TextSegmentationEnhancement(field: MeaningField.instance),
      ],
      ReadingField.instance: [
        ClearFieldEnhancement(field: ReadingField.instance),
      ],
      SentenceField.instance: [
        ClearFieldEnhancement(field: SentenceField.instance),
        TextSegmentationEnhancement(field: SentenceField.instance),
        SentencePickerEnhancement(field: SentenceField.instance),
        OpenStashEnhancement(field: SentenceField.instance),
        PopFromStashEnhancement(field: SentenceField.instance),
      ],
      CueSentenceField.instance: [
        ClearFieldEnhancement(field: CueSentenceField.instance),
        TextSegmentationEnhancement(field: CueSentenceField.instance),
      ],
      TermField.instance: [
        ClearFieldEnhancement(field: TermField.instance),
        SearchDictionaryEnhancement(),
        OpenStashEnhancement(field: TermField.instance),
        PopFromStashEnhancement(field: TermField.instance),
      ],
      ContextField.instance: [
        ClearFieldEnhancement(field: ContextField.instance),
        OpenStashEnhancement(field: ContextField.instance),
        PopFromStashEnhancement(field: ContextField.instance),
      ],
      PitchAccentField.instance: [
        ClearFieldEnhancement(field: PitchAccentField.instance),
      ],
      FuriganaField.instance: [
        ClearFieldEnhancement(field: FuriganaField.instance),
      ],
      FrequencyField.instance: [
        ClearFieldEnhancement(field: FrequencyField.instance),
      ],
      CollapsedMeaningField.instance: [
        ClearFieldEnhancement(field: CollapsedMeaningField.instance),
        SentencePickerEnhancement(field: CollapsedMeaningField.instance),
        TextSegmentationEnhancement(field: CollapsedMeaningField.instance),
      ],
      ExpandedMeaningField.instance: [
        ClearFieldEnhancement(field: ExpandedMeaningField.instance),
        SentencePickerEnhancement(field: ExpandedMeaningField.instance),
        TextSegmentationEnhancement(field: ExpandedMeaningField.instance),
      ],
      HiddenMeaningField.instance: [
        ClearFieldEnhancement(field: HiddenMeaningField.instance),
        SentencePickerEnhancement(field: HiddenMeaningField.instance),
        TextSegmentationEnhancement(field: HiddenMeaningField.instance),
      ],
      TagsField.instance: [
        ClearFieldEnhancement(field: TagsField.instance),
        SaveTagsEnhancement(),
      ],
      ClozeBeforeField.instance: [
        ClearFieldEnhancement(field: ClozeBeforeField.instance),
      ],
      ClozeAfterField.instance: [
        ClearFieldEnhancement(field: ClozeAfterField.instance),
      ],
      ClozeInsideField.instance: [
        ClearFieldEnhancement(field: ClozeInsideField.instance),
      ],
    };

    enhancements = Map<Field, Map<String, Enhancement>>.unmodifiable(
      availableEnhancements.map(
        (field, enhancements) => MapEntry(
          field,
          Map<String, Enhancement>.unmodifiable(
            Map<String, Enhancement>.fromEntries(
              enhancements.map(
                (enhancement) => MapEntry(enhancement.uniqueKey, enhancement),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Populate maps for actions at startup to optimise performance.
  void populateQuickActions() {
    /// A list of actions that the app will support at runtime.
    final List<QuickAction> availableQuickActions = [
      AddToStashAction(),
      CopyToClipboardAction(),
      ShareAction(),
      PlayAudioAction(),
    ];

    quickActions = Map<String, QuickAction>.unmodifiable(
      Map<String, QuickAction>.fromEntries(
        availableQuickActions.map(
          (quickAction) => MapEntry(quickAction.uniqueKey, quickAction),
        ),
      ),
    );
  }

  /// Return the export directory under the internal app directory. This also
  /// initialises the folder if it does not exist (migrating the legacy
  /// `hibikiExport` name in place, see `export_directory.dart`), and includes
  /// a .nomedia file within the folder.
  Future<Directory> prepareExportDirectory() async {
    final Directory exportDirectory = prepareExportDirectoryAt(
      appDirectory.path,
      onMigrationError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('AppModel.prepareExportDirectory.renameLegacy', e, stack),
    );
    await platformServices.directory.excludeFromMediaScanner(
      exportDirectory.path,
    );

    return exportDirectory;
  }

  /// Preloads the app icon so that there is no pop-in.
  final Image appIcon = Image.asset('assets/meta/icon.png');

  /// Injects licenses to be displayed in the licenses page that aren't
  /// pre-included by Flutter upon compilation but are included as assets:
  /// every `assets/licenses/*.txt` plus the generated native-dependency
  /// bundle `assets/licenses/native/` (see `asset_licenses.dart`).
  Future<void> injectAssetLicenses() async {
    registerAssetLicenses(rootBundle);
  }

  /// TODO-1260：启动期对**数据根**做 IO 的关键 await 的超时上限。旧代码这些 await 若
  /// 因自定义数据根所在磁盘掉线而永不返回，会让 `initialise()` 无限挂起（首帧不出、
  /// 无限加载），而 `initialise()` 的顶层 try/catch 只接异常、接不住 hang。给这些 await
  /// 叠超时后，超时抛 [TimeoutException]→落顶层 catch→`_initError` 错误屏（有 Retry），
  /// 把「无逃生的无限 hang」变成「可重试的错误」。取 12s：远大于本机盘正常耗时（毫秒级），
  /// 只在盘真掉线 / 卡死时触发。
  static const Duration _initIoTimeout = Duration(seconds: 12);

  /// 给启动关键 IO 的 [Future] 叠一层超时：超时抛带**步骤名**的 [TimeoutException]，
  /// 让错误屏文案能指出卡在哪一步。
  Future<T> _guardInitIo<T>(String step, Future<T> future) => future.timeout(
    _initIoTimeout,
    onTimeout: () => throw TimeoutException(
      'AppModel.initialise 卡在「$step」超过 ${_initIoTimeout.inSeconds}s 未返回'
      '（多半是自定义数据根所在磁盘掉线 / 卡死）',
      _initIoTimeout,
    ),
  );

  /// BUG-6371：搬到一半被打断的数据根账本所在的文件；没有要恢复的搬移时为 null。
  Future<File?> _pendingDataRootMoveJournal() async {
    final Directory platformSupport =
        await AppPaths.platformSupportRootDirectory();
    final File journalFile = File(
      AppStorageArea.dataRootMoveJournal.pathUnder(platformSupport.path),
    );
    return await journalFile.exists() ? journalFile : null;
  }

  /// 恢复上次中断的数据根搬移（BUG-6371），只由主进程做，且必须先于
  /// [_prepareRuntimeDirectories]：安装向导的引导文件与数据根解析都要看旧根里有没有库，
  /// 库还滞留在新位置时会把旧用户认成全新安装。
  ///
  /// **不**套 [_guardInitIo]：要搬回 / 清理的文件可能很多，超时抛掉的只是等待，恢复本身
  /// 停不下来，错误屏的「重试」会和它同时动同一批文件。进行中由 [dataRootRecoveryActive]
  /// 让根组件显示「正在恢复」。恢复不了时抛 [DataRootMigrationRecoveryException]，进失败页
  /// 写明数据在哪，绝不往下走去新建空库。
  Future<void> _recoverInterruptedDataRootMove() async {
    final File? journalFile = await _guardInitIo(
      'locate-data-root-move-journal',
      _pendingDataRootMoveJournal(),
    );
    if (journalFile == null) return;
    ErrorLogService.instance.markInitStep('recover-data-root-move（恢复中断的数据搬移）');
    _dataRootMigrationTask.begin();
    _dataRootRecoveryActive = true;
    notifyListeners();
    final DataRootMoveRecoveryReport? recovery;
    try {
      recovery = await DataRootMigrator.recoverFromJournal(
        journalFile: journalFile,
        isTargetCommitted: (DataRootMoveTargetSnapshot target) =>
            AppPaths.isDataRootMoveTargetCommitted(
              dataRootPrefValue: target.dataRootPrefValue,
              androidDocumentsLocation: target.androidDocumentsLocation,
              isDefaultLocation: target.isDefaultLocation,
            ),
      );
    } finally {
      _dataRootMigrationTask.end();
      _dataRootRecoveryActive = false;
      notifyListeners();
    }
    if (recovery == null) return;
    ErrorLogService.instance.logDataLocation(
      'DataRootMigration.recovered',
      'outcome=${recovery.outcome.name} '
          'oldDocs=${recovery.oldDocumentsRoot} '
          'newDocs=${recovery.newDocumentsRoot} '
          'oldSupport=${recovery.oldSupportRoot} '
          'newSupport=${recovery.newSupportRoot} '
          'leftovers=${recovery.leftoverPaths.length}',
    );
  }

  /// 辅助进程 / 引擎（`:popup`、无界面复习写入宿主）在有未恢复的搬移时拒绝初始化：它们和
  /// 主界面不在同一个 isolate，自己去恢复会与主界面的恢复同时动文件；不恢复就往下走，则会
  /// 按旧根新建空库，还会挡住之后的恢复。
  Future<void> _refuseWhileDataRootMoveUnfinished() async {
    final File? journalFile = await _pendingDataRootMoveJournal();
    if (journalFile == null) return;
    throw DataRootMigrationRecoveryException(
      t.data_storage_recovery_open_main_app,
      journalPath: journalFile.path,
    );
  }

  /// Prepare application data and state to be ready of use upon starting up
  /// the application. [AppModel] is initialised in the main function before
  /// [runApp] is executed.
  Future<void> _prepareRuntimeDirectories() async {
    // Windows 安装向导里选的「数据存储位置」经一次性引导文件送达，必须在 resolve
    // 读 data_root pref 之前消费（全新安装才生效，见该函数契约）。
    await consumeInstallerDataRootBootstrap();
    // TODO-935 E0：三个数据根经唯一入口 [AppPaths] 解析（内部已honor测试分支
    // [fushiTestDirectory]，故行为与旧的 test/production 双分支逐字节等价）。
    _appPaths = await AppPaths.resolve();
    // 拍板台 nLXhu0d7gV：iOS 书库搬出 Documents 时搬不动的条目要能被看见（下次启动重试）。
    for (final String failure in AppPaths.iosDocumentsVacateFailures) {
      ErrorLogService.instance.log(
        'AppPaths.iosDocumentsVacateFailed',
        failure,
      );
    }
    // iOS 收件箱的子目录（「文件」App 里的 Books / Video / Manga 与预留的 Games）开机即建好，
    // 用户第一次打开「我的 iPhone › Fushi」就知道往哪拖。best-effort：建不出来只是
    // 少了引导，导入时会再建。
    if (ImportInbox.isSupported) {
      unawaited(
        ImportInbox.ensureKindFolders(
          await AppPaths.importInboxDirectory(),
        ).catchError((Object e, StackTrace stack) {
          ErrorLogService.instance.log(
            'ImportInbox.ensureKindFolders',
            e,
            stack,
          );
        }),
      );
    }
    // TODO-1236：把上游 `fushi_audio` 的有声书持久根解析接到 `AppPaths`（它无法 import
    // AppPaths）。这样桌面自定义数据根生效后，有声书新导入落数据根下的 `audiobooks/`
    // （与 TODO-1226 迁移白名单一致），而不是落回平台 Documents。
    AudiobookStorage.documentsRootResolver = AppPaths.documentsRootDirectory;
    _temporaryDirectory = _appPaths.tempRoot;
    _appDirectory = _appPaths.documentsRoot;
    _databaseDirectory = _appPaths.supportRoot;
    // 第 3 批 D2：库里的路径列存逻辑路径，运行期经引擎根注册表解析；根表与 v183 迁移
    // 用的是同一张（[AppDatabaseHostContexts.liveRoots]）。必须在开库前登记。
    await registerAppStorageRoots();
  }

  /// 主入口同步登记，启动重试与冷启动都从这组前置步骤开始。
  final StartupPreparation startupPreparation = StartupPreparation();

  /// 主进程初始化第一次成功时执行一次的启动装配（BUG-6040，见 [AfterInitialiseWiring]）。
  final AfterInitialiseWiring _afterInitialiseWiring = AfterInitialiseWiring();

  /// 登记 [wiring]：主进程初始化成功（首启或出错页重试转成功）时执行一次；初始化失败时
  /// 不执行。`main()` 在 [initialise] 之前登记，不自己判断初始化成没成功。
  void runAfterFirstInitialise(VoidCallback wiring) =>
      _afterInitialiseWiring.register(wiring);

  /// Public entry point for app initialisation.
  ///
  /// BUG-815: serialises initialisation. If a run is already in flight (e.g. the
  /// loading-watchdog Retry firing while main()'s init is still going on a slow
  /// cold start), concurrent callers share that single run instead of starting a
  /// SECOND init that races the first over [_database] / repositories /
  /// [_isInitialised]. Once the run completes — success OR [_initError] (the body
  /// catches internally and never rethrows, so this future always resolves
  /// normally) — the guard clears, so a genuine retry-after-error still starts a
  /// fresh attempt.
  Future<void> initialise() {
    final Future<void>? existing = _initInFlight;
    if (existing != null) return existing;
    final Future<void> run = _runInitialisation(_InitOutlet.main);
    _initInFlight = run;
    return run.whenComplete(() {
      if (identical(_initInFlight, run)) _initInFlight = null;
    });
  }

  /// One-shot initialisation body. Never call directly — always go through
  /// [initialise] so the in-flight guard holds; failures reach the init outlet
  /// through [_runInitialisation].
  Future<void> _initialiseOnce() async {
    await startupPreparation.run();
    debugPrint('[Fushi] init: PackageInfo + DeviceInfo');

    /// Prepare entities that may be repeatedly used at runtime.
    StartupTimeline.mark('init-enter');
    _packageInfo = await PackageInfo.fromPlatform();
    _mediaTrackingAppVersion = _packageInfo.version;
    final String runningVersion = resolveCurrentAppVersion(
      _packageInfo.version,
    );
    _whatsNew = WhatsNewController(
      prefs: () => prefsRepo,
      runningVersion: runningVersion,
      runningSeq: currentReleaseSequence(
        version: runningVersion,
        buildNumber: _packageInfo.buildNumber,
      ),
    );
    // 媒体服务器认证头的客户端身份（产品名 / 本机设备名 / 应用版本，
    // AL8qJr6yr-）：之后所有 Jellyfin / Emby 请求都按它报。
    mediaServerClientIdentity = await resolveMediaServerClientIdentity(
      platformServices.deviceInfo,
      version: _packageInfo.version,
    );

    StartupTimeline.mark('package+device-info');
    await _recoverInterruptedDataRootMove();
    StartupTimeline.mark('data-root-move-recovered');
    debugPrint('[Fushi] init: directories (early, needed for DB)');
    // TODO-1260：这一步内部解析数据根（含对自定义数据根盘的 stat）。盘掉线时最易 hang，
    // 故写启动面包屑 + 叠超时（超时→错误屏 Retry，不再无限加载）。
    ErrorLogService.instance.markInitStep(
      'resolve-data-roots（AppPaths.resolve / 数据根 stat）',
    );
    await _guardInitIo('resolve-data-roots', _prepareRuntimeDirectories());

    // W2-7：存量书库目录 hoshi_books → fushi_books 就地改名。必须在 DB 打开
    // **之前**跑：v72 迁移在首次打开时把 extract_dir / image_url 里的目录段
    // 改写成新名，先改磁盘再开库，同一次启动内两侧一致。改名失败不阻塞
    // （上报错误日志，下次启动重试自愈；旧目录原地保留，数据零丢失）。
    migrateLegacyBooksDirectoryAt(
      _appDirectory.path,
      onMigrationError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('AppModel.migrateLegacyBooksDirectory', e, stack),
    );

    StartupTimeline.mark('data-roots');
    debugPrint('[Fushi] init: Drift database');
    ErrorLogService.instance.markInitStep('open-database（Drift 打开 fushi.db）');
    // 更新前还原点的元数据记下写它的 app 版本（fushi_core 自己不知道版本号）。
    RestorePointStore.appVersion = runningVersion;
    // 换库前让别的进程交出库（拍板 design-db-swap-handover）：只有主进程登记——Android
    // 结束开着同一个库的 `:popup` / `:second_screen`；桌面 / iOS 没有别的进程，平台实现为空。
    registerDatabaseHolderEviction(
      platformServices.lifecycle.stopDatabaseHolderProcesses,
    );
    // 上次「恢复更新前的数据」崩在中途 / 有 v183 时期的库旁旧快照：在主库与复习库的任何
    // 连接之前（持升级锁）补完、收编。
    await RestorePointStore(_databaseDirectory.path).settleBeforeOpen();
    // BUG-6060：覆盖导入恢复可能替换复习库、回灌主库。必须先持换库排他锁补完，
    // 再创建正式会话（活连接持共享锁），不能等到读同步设置前才恢复。
    await BackupRestoreService.recoverPendingRestore(_databaseDirectory.path);
    // Android 主进程里替辅助进程执行写入的无界面引擎（BUG-5542）在主界面开主库之前交出主库。
    final DatabaseSession session = await _openDatabaseSession(
      // 主库向进程级只读判据登记（存储写入层的唯一执行点，[StorageWriteGate]）：界面、
      // 后台任务、控制通道写的是同一个库，不各自在入口判。
      FushiDatabase.open(
        _databaseDirectory.path,
        access: StorageWriteAccess.gated(_storageReadonlyWithNotices),
        hostContext: AppDatabaseHostContexts.live,
      ),
      label: 'main',
      srs: (
        isMainProcess: true,
        beforePrimaryOpen: Platform.isAndroid
            ? SrsWriteRelayHostChannel.claimPrimary
            : null,
      ),
    );
    // v183 宿主文件步骤：主库升级之后、任何媒体服务读写文件之前（设计 §2.5）。
    // 不受功能模块开关控制：旧 JSON 下载计划在「浏览」关着时也要导入（N1）。执行器跟着
    // 这一代库走；同一个实例也是各步骤消费端的重试入口（LNReader 面的「状态读取失败 →
    // 重试」），见 [_runHostStep]。
    await _runHostSteps(session);
    // 上次改下载根「搬已下载内容」中途崩溃：在任何读写下载目录的服务起来之前，按库里的
    // 下载根是否已提交续完或撤回（[DownloadRootMigrator.recoverInterruptedMove]）。
    final DownloadRootMoveRecovery? downloadRootRecovery = await session
        .whileOpen(downloadCenter.recoverInterruptedDownloadRootMove());
    if (downloadRootRecovery != null) {
      ErrorLogService.instance.log(
        'AppModel.downloadRootMoveRecovery',
        downloadRootRecovery.toString(),
        StackTrace.current,
      );
    }
    // 上一个进程硬退出留下的 `running` 刮削 run 收成中断：本进程的刮削批次都在
    // initialise 之后才起，这里先于它们（F8：不再挂在开库的 beforeOpen 里）。
    await session.database.interruptStaleVideoSourceScrapeRuns();
    // 上次就地更新漫画卷时断在半路的有声内容：在任何标注 / 生成 / 播放 / 来源扫描之前认下，
    // 这些卷从此算忙着（BUG-6339；只列一次目录）。真去换页号放到后台：它要先等书库根的导入
    // 残留清扫完，断在拷贝半路的书目录那时才还原好。
    if (!isAuxiliaryProcess) {
      await session.whileOpen(MangaAudioPageUpdates.adoptAll());
      session.postResourceCallback('settleMangaAudioPages', (
        SessionCallback callback,
      ) async {
        await MangaAudioPageUpdates.settleAll(callback.database);
      });
    }
    // 只有 audioRoot 的旧目录模式有声书行：把目录里的音频清单落进文件列表，之后播放 /
    // 同步 / 批量制卡只认存下来的顺序（幂等；要探目录，外接盘 / 网络盘可能慢，所以
    // 不挡启动。书架探断链 [SrtBookRepository.probeMissingAudioUids] 也会跑一次兜住
    // 没落成的行）。
    session.postResourceCallback('materializeLegacyAudioRoots', (
      SessionCallback callback,
    ) async {
      await materializeLegacyAudioRoots(callback.database);
    });
    _startLibraryEnrichment(session);
    _startManagedFileKeeper(session);
    _installMediaServerRouteFailover(session);
    // 服务器曲目的离线副本（v175）：进程内索引跟着表走，播放项据此换成本地文件。
    // 单例的表订阅绑的是这一代连接：本代关闭时撤掉，下一代重新 attach。
    session.own<MusicServerDownloadIndex>(
      () => MusicServerDownloadIndex.instance..attach(session.database),
      (MusicServerDownloadIndex index) => index.detach(session.database),
      label: 'MusicServerDownloadIndex.attach',
    );
    // 服务器曲目离线 / 配置删了时没送达的播放与收藏（v176 补发队列）：「连不上」的判据补上
    // Jellyfin 传输层自己的异常；补发时找当前配置的 Jellyfin / Subsonic。
    musicServerUnreachable = (Object e) =>
        e is JellyfinTransportException || musicServerReportUnreachable(e);
    session.own<MusicServerOfflineQueue>(
      () => MusicServerOfflineQueue.instance
        ..attach(
          session.database,
          browsers: () async => <MusicServerBrowser>[
            for (final MusicServerBinding b in (await loadMusicServerBindings(
              this,
            )).values)
              b.browser,
          ],
        )
        ..onFavoriteApplied = (String serverId, String itemId, bool fav) =>
            MusicServerFavoriteStore.instance.confirm(
              serverId,
              MusicServerItemKind.track,
              itemId,
              fav,
            ),
      (MusicServerOfflineQueue queue) => queue.detach(session.database),
      label: 'MusicServerOfflineQueue.attach',
    );
    // 音乐来源扫完 → 缺 ReplayGain 标签的曲目进后台 EBU R128 测量（设计 §7.3）。
    // 同时把还没有 MV 的本机曲目和附近的视频 / 蓝光流做一轮声纹匹配（只对没对过的）。
    onMusicSourceScanned = () {
      unawaited(musicHost.musicLoudness.schedule());
      unawaited(musicHost.musicVideoAutoMatch.schedule());
    };
    // 游戏来源扫完 → 游戏库缓存重载 + 新游戏后台补封面（反馈 9Rm_8JEkGM）。
    onGameSourceScanned = (List<String> created) =>
        unawaited(adoptSourceScannedGames(galgameRepo, created));
    // 来源扫描给视频 / 有声书挑外挂字幕按 app 的首选字幕语言排序。
    appScanSubtitleLanguagePreference = () => preferredSubtitleLanguageTag;

    StartupTimeline.mark('db-open+srs-host');
    // 覆盖导入保留的覆盖前快照过了保留期就删（维护者 2026-11-16 拍板）。放在
    // recoverPendingRestore 之后：它可能刚把半途中断的覆盖导入收尾、换上新快照。
    await BackupRestoreService.pruneExpiredOverwriteSnapshot(
      _databaseDirectory.path,
    );

    StartupTimeline.mark('pending-restore');
    // 书库根位置的启动期纠正要能从反馈日志里看见（反馈 RCv76PPoiJ 时这一步做了什么
    // 完全无迹可查）。库里存逻辑路径（第 3 批 D2）：根换了位置（iOS 每次更新换容器
    // UUID、Android 内外部判定翻转）只需按本次解析出的根登记，库不改写。
    for (final String note in AppPaths.androidLocationCorrections) {
      ErrorLogService.instance.logDataLocation(
        'AppPaths.androidLocation',
        note,
      );
    }
    // 拍板台 review-library-anchor-both-roots：两个书库根都有书、主库作证选定之后，
    // 把散在落选根里的书并回书库根（搬文件 + 把这批行的根从落选根改成书库根；有内容
    // 不同的同名文件就整次放弃、什么都不动）。
    final Directory? strayLibraryRoot = AppPaths.androidStrayLibraryRoot;
    if (strayLibraryRoot != null) {
      final AndroidStrayMergeOutcome merge = await AndroidStrayLibraryMerge.run(
        db: _database,
        libraryRoot: _appDirectory,
        strayRoot: strayLibraryRoot,
      );
      ErrorLogService.instance.logDataLocation(
        'AppPaths.androidStrayLibrary',
        '${strayLibraryRoot.path} → ${_appDirectory.path}：${merge.describe()}',
      );
    }
    // BUG-5490：本次启动用的数据根。只在和环里上一次记的不一样时占一条——平静的启动
    // 不写盘；书库根换了位置（迁移、Android 内外部判定翻转、iOS 容器换代）的那次启动
    // 则留下「从哪次起变了」的证据，丢数据后重开再提反馈也还在。
    ErrorLogService.instance.logDataLocationIfChanged(
      'AppModel.dataRoots',
      dataRootsDiagnostic(
        libraryRoot: _appDirectory.path,
        supportRoot: _databaseDirectory.path,
        androidLocation: AppPaths.decidedAndroidDocumentsLocation,
      ),
    );
    // BUG-5492：书库消失哨兵（只 Android：外部 `Android/data` 书库能被文件管理器 / 电脑 /
    // 清理工具整树删掉）。必须在书库根判定、散书合并之后：此刻的
    // `_appDirectory` 才是本次真正用的书库根。只判定、只写哨兵与记录，不动书库文件；
    // 发现被清空就把现场留在记录里，首页提示用户上传日志。
    if (Platform.isAndroid) {
      final LibrarySentinelResult sentinel = await LibrarySentinel.check(
        libraryRoot: _appDirectory,
        supportRoot: _databaseDirectory,
      );
      final LibraryVanishIncident? incident = sentinel.incident;
      if (incident != null) {
        ErrorLogService.instance.logDataLocation(
          'LibrarySentinel',
          incident.describe(),
        );
      } else if (sentinel.status == LibrarySentinelStatus.error) {
        ErrorLogService.instance.logDataLocation(
          'LibrarySentinel',
          '检查失败（未改动任何文件）：${sentinel.error}',
        );
      } else if (sentinel.status != LibrarySentinelStatus.intact) {
        ErrorLogService.instance.logDataLocation(
          'LibrarySentinel',
          '${sentinel.status.name}：${_appDirectory.path}',
        );
      }
    }
    // BUG-5570：哨兵只看书库根里那一个文件，哨兵还在时书库内容部分丢失（整树被清后部分
    // 恢复、外部工具删掉大部分书目录）它看不出来。拿数据库当账本对一遍受管文件在不在：
    // 后台 isolate 只读另开连接、逐条 stat，不挡冷启动；书库根不可读（卷未挂载、权限被
    // 收回）不判。只判定、只写现场文件，不动任何行与文件。五端都跑：部分丢失哪端都会有。
    _libraryContentAudit = LibraryContentAudit.run(
      libraryRoot: _appDirectory,
      supportRoot: _databaseDirectory,
    );
    unawaited(
      _libraryContentAudit!.then((LibraryContentAuditResult audit) {
        final LibraryContentLoss? loss = audit.loss;
        switch (audit.status) {
          case LibraryContentAuditStatus.clean:
            return;
          case LibraryContentAuditStatus.incident:
            ErrorLogService.instance.logDataLocation(
              'LibraryContentAudit',
              loss!.describe(),
            );
          case LibraryContentAuditStatus.minor:
          case LibraryContentAuditStatus.alreadyReported:
            // 同一批缺失每次启动只在内容变了时占一条，平静的启动不写盘。
            ErrorLogService.instance.logDataLocationIfChanged(
              'LibraryContentAudit',
              '${audit.status.name}：${loss!.summary()}',
            );
          case LibraryContentAuditStatus.rootUnreadable:
            ErrorLogService.instance.logDataLocationIfChanged(
              'LibraryContentAudit',
              '书库根不可读，未对账：${_appDirectory.path}',
            );
          case LibraryContentAuditStatus.error:
            ErrorLogService.instance.logDataLocationIfChanged(
              'LibraryContentAudit',
              '对账失败（未改动任何文件）：${audit.error}',
            );
        }
      }),
    );
    //    cloud backup backend can now coexist);
    // 4) BUG-1576: drop the pre-decoupling GLOBAL folder cache. Two channels
    //    took turns writing that single pair of keys, so its value can no
    //    longer be attributed to any one remote — and an interconnect/WebDAV
    //    folderId is an ABSOLUTE URL, which the other channel would then hit
    //    (Basic credentials attached). It is a pure cache: every backend
    //    re-resolves its root/book folders by name on the next sweep.
    StartupTimeline.mark('sandbox-relocation');
    await SyncRepository(_database).migrateSmbToWebDav();
    await SyncRepository(_database).migrateInterconnectBackendToToggle();
    await SyncRepository(_database).migrateFolderCacheToPerChannel();

    // iOS 常驻来源文件夹：按书签恢复安全作用域访问并在 app 生命周期内持有
    // （BUG-3697）。视频来源是原地播放，播放器 / 字幕 / 制卡都要读原文件。不阻塞
    // 启动：扫描与播放前会各自等它跑完（`ensureSourceAccess` / `ensureForPath`）。
    // 其它平台 no-op；弹窗词典 / 悬浮词典进程不经 initialise()，那边不读来源。
    StartupTimeline.mark('sync-pref-migrations');
    SourceFolderAccess.instance.activateAllOnStartup(_database);

    /// Prepare all repositories (objects created first, then loaded in
    /// parallel to avoid serial await chains).
    // 偏好先装载完，再建 / 装载其余仓库：下面的装配点与并行装载的仓库都会读偏好，
    // 没装载就读直接抛（[PrefsCore.rawOf]）——以前那是静默拿默认值（BUG-207 一类）。
    // 装载完才交出（[_adoptLoadedPrefs]），装载期间读 prefsRepo 一直抛。
    final PreferencesRepository loadedPrefs = PreferencesRepository(_database);
    await loadedPrefs.loadFromDb();
    _adoptLoadedPrefs(loadedPrefs);
    // 下载根的唯一取值口：在线漫画书架、音乐插件下载等不经 AppModel 的消费方
    // 都从 [DownloadRoot.current] 拿当前下载布局（「下载」设置里那一个目录）。
    DownloadRoot.install(downloadCenter.currentDownloadLayout);
    // 导入 / 归组后的合集 AI 排序（自动路径）按偏好里的 AI 指派决定发不发请求；
    // 每次现取，设置页改了立即生效。弹窗进程不装，自动路径在那边是 no-op。
    installCollectionAiOrderSettings(loadedPrefs);
    // iOS「播放学习语音时压低其他音频」：开播时现取。
    learningAudioDuckingEnabledReader = () => effectiveLearningAudioDucking(
      SettingApplicabilityInputs(modules: moduleVisibility, prefs: loadedPrefs),
      loadedPrefs.get(kLearningAudioDuckOthersPref),
    );
    // 音乐列表 / 网格的「色块 / 列表」样式记忆（按视图种类分键）读写这份仓库。
    MusicViewStyleStore.instance.bind(loadedPrefs);
    LibrarySectionHistory.bind(loadedPrefs);
    // 库页 / 更新中心等共用的二级页签：没有显式顺序存储时读写这份偏好。
    sectionTabOrderAppFallback = _appSectionTabOrderStore;
    // 「互联主机」AI 提供商的客户端出口：按 hostId 找已配对主机、经它的鉴权通道转发
    // （弹窗进程不装：那边没有 AI 功能入口）。
    aiRelayTransport = AppAiRelayTransport(SyncRepository(_database));
    // AI 整理库「导入后自动整理」（spec 2026-10-20 §10.2）：同一处装配，弹窗 /
    // 悬浮词典进程不经 initialise()，那边自动路径是 no-op。
    installLibraryOrganizeAutomatic(
      LibraryOrganizeAutoHost(
        db: _database,
        prefs: loadedPrefs,
        nameLanguage: () => appLocale.toLanguageTag(),
      ),
    );
    // AI 库管家自动路径（spec 2026-11-18 §9，默认关，用户自己打开后才跑）：开着时
    // 接管上面那套自动整理的触发点（scheduleAutomaticLibraryOrganize 内部转交）。
    // 编排器经进程级操作上下文拿操作目录，根组件登记前那几次触发什么都不做。
    installLibraryCurateAutomatic(
      LibraryCurateAutoHost(
        settings: loadedPrefs,
        autoOn: () => prefsRepo.libraryCurateAuto,
        aiModuleEnabled: () => isAiModuleEnabled(moduleVisibility),
      ),
    );
    // Anki 制卡设置的存储换成 Drift（并把 SharedPreferences 旧值一次性搬过来），
    // 再做依赖它的后端选择（[PlatformServices.init] 读设置选 AnkiConnect / 同步
    // 客户端）。两步都必须早于下面任何 loadSettings（ensureDefaultProfile 会快照
    // Anki 设置），否则读到的是 SP 那份进程内旧缓存（反馈 fiwDIpFep7）。
    await installDriftAnkiSettingsStore(() => _database);
    // 推荐包回执是设备本地文件、不随备份恢复消失：据它认出「新用户在引导里导入了推荐包」。
    final bool freshOnboardingPackImport = await RecommendedPackTutorialState(
      appDirectory,
    ).hasImportReceipt;
    // 制卡「作品名标签挂在分类标签下」出厂默认：新装默认开、老用户升级保留关。
    // 必须在 SP 迁移之后、ensureDefaultProfile 快照默认 Profile 之前跑。
    await settleAnkiTagNestTitleInstallDefault(
      database: _database,
      prefs: loadedPrefs,
      freshOnboardingPackImport: freshOnboardingPackImport,
    );
    StartupTimeline.mark('anki-settings-store');
    await platformServices.init();
    final BaseAnkiRepository ankiRepo = platformServices.createAnkiRepository();
    final profileRepo = ProfileRepository(
      _database,
      ankiRepo,
      // BUG-1994：切 profile 时「这本词典装没装」只认磁盘目录。闭包是惰性的，
      // 只在 applyProfile（用户操作）里调，那时 late 的资源目录早已就位。
      isDictionaryInstalled: isDictionaryInstalledOnDisk,
      // 组合迁移（ensureDefaultProfile 里归一）：复习库归属判据与原快照备份。
      srsUserData: comboSrsUserData,
      comboMigrationBackupDirectory: comboMigrationBackupDirectory,
      normalizesCombos: !isAuxiliaryProcess,
    );
    // 系统语音兜底（「朗读声音」里的系统语音预设拿不到 AppModel）按已装词典
    // 的词头语言定语言：现读，词典增删即时生效（BUG-3669）。
    systemTtsDictionaryLanguages = () => installedDictionarySourceLanguages;
    // 制卡抽取并发按低内存模式现算（引擎不持有 AppModel）。
    ImmersionMiningEngine.lowMemoryModeReader = () => prefsRepo.lowMemoryMode;
    mediaHistoryRepo = MediaHistoryRepository(_database);

    StartupTimeline.mark('platform-services');
    debugPrint('[Fushi] init: repositories (parallel)');
    await Future.wait(<Future<void>>[
      profileRepo.ensureDefaultProfile(),
      // 查词历史不挡首帧：十条历史是几 MB 的 JSON，同步解析要几百毫秒
      // （实测 Windows 370-566 ms，手机更久），在后台 isolate 里解完再通知重画。
      dictRepo.loadFromDb(deferHistory: true),
      mediaHistoryRepo.loadFromDb(),
    ]);
    StartupTimeline.mark('repositories-load');
    // 按 host 记账的状态：升级前按旧口径（每条老地址各自的伪 id）落下的键并进规范键
    // （host_keyed_state.dart）。先于下面的配对改写与词典目录服务。主库提交后再搬复习库，
    // 成功才清掉地址上的归并标记；失败记日志，下次启动重来。
    try {
      // 辅助进程不能写复习库，也不能抢先清掉主进程要消费的 v185 地址标记。
      if (!isAuxiliaryProcess) {
        await SyncRepository(_database).settleHostKeys();
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.settleHostKeys', e, stack);
    }
    // 全局「远程查词」开关并入每台 host 的「用这台服务器查词典」：原先关着的，把
    // 已配对 host 的开关一次性关掉，更新后不会突然开始向服务器查词 / 拉目录。必须
    // 先于目录服务启动（它一启动就给查词 host 拉目录）；改了配对列表就让词典仓库
    // 按新的 host 集合重读。
    if (await loadedPrefs.settleRemoteLookupHostSwitches(
      SyncRepository(_database),
    )) {
      await dictRepo.reloadRemoteDictionaries();
    }
    // v153：服务器托管词典目录（词典仓库已装载，目录对账后让它重读）。
    _startRemoteDictionaryCatalog();
    _forwardPreferenceChanges(session);
    navRailExpandedNotifier.value = loadedPrefs.navRailExpanded;
    // 封面模式默认是音画同步片段：2026-09-28 被钉成 GIF 的存量安装在这里迁一次。
    await loadedPrefs.settleMiningImageModeInstallDefault();
    // 阅读器工具栏样式一次性强制悬浮（含各 Profile 快照），之后尊重用户选择。
    await loadedPrefs.settleReaderToolbarStyleFloating();
    // 「图片暂停」从逐书改成全局（拍板台 SKqOPc00k6）：全局键没写过时接续最近一本书的
    // 值。先于任何有声书会话起播（会话直接读全局值）。
    await loadedPrefs.settleAudiobookImagePauseGlobal(
      AudiobookStateStore(_database),
    );
    // 「挖词目标」出厂默认：新装 Fushi 复习、老用户照旧 Anki 且复习模块保持关（不提醒）。
    await loadedPrefs.settleSrsMiningTargetInstallDefault(
      freshOnboardingPackImport: freshOnboardingPackImport,
    );
    // 复习默认开之后，新装用户从不经过 [setModuleEnabled] 打开复习，那里「第一次打开
    // 复习时把日界设成凌晨 4 点（与 Anki 一致）」的落点就够不着：在这里补同一条规则。
    // 只在日界从没设过时写（老用户迁移后复习是关的，走不到这里）。
    // 经模块可见性判：正式版构建里复习整体缺席，不该替用户改统计日界。
    if (moduleVisibility.isEnabled(ModuleId.srs) &&
        loadedPrefs.getPref(kStatDayResetHourPrefKey) == null) {
      await prefsRepo.setStatDayResetHour(SrsDayContext.defaultRolloverHour);
    }
    // TexthookerService 是没有 ref 的进程级单例：接上现读偏好的读取器，不推副本。
    // 推副本要在启动 / 改开关 / 切 Profile 各补一次，漏了切 Profile 那次开关就停在
    // 旧 Profile 的值上（BUG-5891）。
    bindTexthookerPreferenceReaders(TexthookerService.instance, loadedPrefs);
    // 代理是**进程级**网络出口配置，却只存在偏好里；同步层的单例（GoogleDriveAuth 等）
    // 拿不到 AppModel，以前就只能各自裸连——BUG-1348 的谷歌云盘登录超时正是如此。四个
    // 代理读取器的绑定已下沉到 `PreferencesRepository.loadFromDb()`（偏好变得可读的
    // 那一刻），这样弹窗词典等**其它**入口不必各自记得补一行——漏一处就是一整个进程
    // 拿不到用户选的模式/凭据。这里只留更新专用的那个。
    appUpdateDownloadSourceReader = () => prefsRepo.updateDownloadSource;
    updateManifestFloorReader = () => prefsRepo.updateManifestSignedAt;
    updateManifestFloorWriter = (String value) =>
        prefsRepo.setUpdateManifestSignedAt(value);
    // 主入口与精简词典入口共用装配，并等系统代理就绪后再启动网络服务。
    StartupTimeline.mark('pref-settles');
    await installAppNetworkBindings();
    StartupTimeline.mark('network-bindings');
    downloadCenter.applyEmbeddedTorrentProxy();
    _applyMemoryPolicy();
    // BUG-1647：lazy getter 可能已提前建过实例；替换前先取消其重试定时器，
    // 否则旧定时器会拿着旧 repository 继续同步。
    _mediaTrackingServiceSlot.replace(session, _buildMediaTrackingService);
    _startTrackingPlugins();
    // 视频库后台维护（封面路径自愈 / 缺封面回填 / 内容指纹补算）跟着这一代连接走，
    // 不挂在视频库页上：页面没开也补，页面重建不重来（架构重构 H5）。
    session.own<VideoLibraryMaintenance>(
      () => VideoLibraryMaintenance.of(session.database)..start(),
      (VideoLibraryMaintenance _) =>
          VideoLibraryMaintenance.release(session.database),
      label: 'VideoLibraryMaintenance',
    );
    // 互联「来源共享」收插件时用的本机插件体系（同步编排在别处建，经全局装配点取）。
    sourceSharePluginStores = sourceSharePluginStoresOf;
    sourceSharePrefWriter = loadedPrefs.replaceSharedSourceListPref;
    // Media tracking module: decided once from existing sign-ins (before
    // the first sync asks the switch).
    await loadedPrefs.settleTrackingModuleInstallDefault(
      hasPluginSignIn: await _trackingPlugins?.hasAnySignIn() ?? false,
    );
    // After the module default is settled: the token move below removes
    // the Bangumi token preference that decision reads.
    _installBundledTrackingPlugins();
    // Does nothing while the module is off (the service asks the switch).
    unawaited(mediaTrackingService.syncNow());

    // 背景图偏好存文件名，先解析目录，首帧就能拼出路径（BUG-5370）。构造与载入
    // 之间不让出事件循环，别处读不到一个还没载入偏好的主题。
    final Directory pageBackdropDir =
        await ThemeNotifier.resolvePageBackdropImageDirectory();
    themeNotifier = ThemeNotifier(_database, () => textTheme)
      ..usePageBackdropImageDirectory(pageBackdropDir);
    themeNotifier.onPreferencesLoaded();
    _forwardThemeChanges(session);

    StartupTimeline.mark('tracking+theme');
    debugPrint('[Fushi] init: directories + system palette (parallel)');
    _browserDirectory = Directory(
      AppStorageArea.browser.pathUnder(appDirectory.path),
    );
    _thumbnailsDirectory = Directory(
      AppStorageArea.thumbnails.pathUnder(appDirectory.path),
    );

    _dictionaryResourceDirectory = Directory(
      EngineStorageArea.dictionaryResources.pathUnder(appDirectory.path),
    );

    _dictionaryImportWorkingDirectory = Directory(
      AppStorageArea.dictionaryImportWorking.pathUnder(appDirectory.path),
    );
    _webArchiveDirectory = Directory(
      AppStorageArea.webArchive.pathUnder(appDirectory.path),
    );

    // TODO-1260：这些目录都派生自数据根（documentsRoot）；盘掉线时 create() 会 hang。
    ErrorLogService.instance.markInitStep(
      'create-runtime-dirs（thumbnails / dictionaryResources 等目录创建）',
    );
    await _guardInitIo(
      'create-runtime-dirs',
      Future.wait(<Future<void>>[
        thumbnailsDirectory.create(recursive: true),
        dictionaryImportWorkingDirectory.create(recursive: true),
        dictionaryResourceDirectory.create(recursive: true).then((_) async {
          if (!isAuxiliaryProcess) {
            await dictRepo.recoverDictionaryInstall(
              dictionaryResourceDirectory,
            );
            await DictionaryInstall.purgeStages(dictionaryResourceDirectory);
          }
          await purgePendingDictionaryDeletes(dictionaryResourceDirectory);
        }),
        refreshSystemPalette(),
        () async {
          _exportDirectory = await prepareExportDirectory();
          _alternateExportDirectory = _exportDirectory;
        }(),
      ]),
    );

    // W2-3：override 封面文件名的 hoshi://→fushi:// 前缀换代一次性清扫
    // （文件名是 identifier 的 hashCode，v73 改写库内 identifier 后旧文件
    // 不再命中）。pref 门控幂等；清扫不干净（rename 失败）不落标记，下次
    // 启动重试。放在 thumbnails 目录建好、DB 迁移已跑完之后。
    StartupTimeline.mark('runtime-dirs+palette');
    if (!loadedPrefs.containsKey(kOverrideThumbnailPrefixMigratedPrefKey)) {
      final bool clean = await migrateOverrideThumbnailPrefixes(
        db: _database,
        thumbnailsDirectory: thumbnailsDirectory,
      );
      if (clean) {
        await loadedPrefs.setPref(
          kOverrideThumbnailPrefixMigratedPrefKey,
          true,
        );
      }
    }

    await _guardInitIo(
      'carry-over-vertical-dicts',
      dictionaryMaintenance.carryOverVerticalDictionaries(),
    );

    // TODO-1260：内部对每本词典的资源目录做 exists() 探测（数据根派生），同样叠超时。
    ErrorLogService.instance.markInitStep(
      'rebuild-dict-paths（词典资源目录 exists + 物化探测）',
    );
    await _guardInitIo('rebuild-dict-paths', dictionaryLookup.scheduleEngine());
    // 装载不套看门狗：在词典引擎 isolate 里、只是慢不是挂（见 [DictionaryLookupService.scheduleEngine]）。
    ErrorLogService.instance.markInitStep('load-dicts（词典引擎装载）');
    await FushiDicts.loadPendingAsync();

    StartupTimeline.mark('dict-paths');
    _localAudioSlot.replace(
      session,
      () => LocalAudioManager(
        prefsRepo: loadedPrefs,
        databaseDirectory: _databaseDirectory,
      ),
    );
    _fileExportManager = FileExportManager(
      exportDirectory: _exportDirectory,
      alternateExportDirectory: _alternateExportDirectory,
    );

    debugPrint('[Fushi] init: populate maps + audio DB (parallel)');
    populateLanguages();
    populateLocales();
    LocaleSettings.setLocaleRaw(appLocale.toLanguageTag());
    // 词形变化语法说明的译文表跟界面语言走（BUG-2038）。装的是一张内存查表，
    // 与词典引擎里那份英文 transforms JSON 无关，所以放在引擎初始化之后也没问题。
    unawaited(applyTransformDescriptionLocale(appLocale.toLanguageTag()));
    // 系统通知设置里的渠道名跟界面语言（拍板台 left3621）：只有主引擎注册了这条
    // 通道，手机端换语言会重启 app，所以每次主引擎初始化推一次整表就够。
    unawaited(syncAndroidNotificationChannelNames());
    populateMediaTypes();
    populateMediaSources();
    populateDictionaryFormats();
    populateEnhancements();
    populateQuickActions();

    StartupTimeline.mark('populate-maps');
    await Future.wait(<Future<void>>[
      JapaneseLanguage.instance.initialise(),
      injectAssetLicenses(),
      _prepareLocalAudioForPlayback(),
    ]);

    debugPrint(
      '[Fushi] init: reader settings + enhancements + quick actions + media sources (parallel)',
    );
    StartupTimeline.mark('language+licenses+local-audio');
    // 本地音频库补内容身份 + 收掉内容相同的重复登记（拍板 pr3481）：要扫库，
    // 后台跑，不挡启动；只在主进程跑（弹窗进程不改登记）。
    unawaited(_normalizeLocalAudioLibrariesQuietly());
    final readerSettings = ReaderSettings(_database);
    await readerSettings.initialise();
    // TODO-1393 self-heal: recover custom-font entries whose stored absolute
    // path went stale (data-root move / pre-fix backup restore that never
    // rebased `font_catalog` / iOS reinstall / profile-import stripped path) by
    // relocating them onto same-basename files still present under the current
    // `<documents>/custom_fonts`. Runs before the font resolution below so the
    // app-wide + subtitle fonts load from healed paths on first paint. Idempotent
    // (a no-op DB touch when every path already resolves).
    try {
      final int relocated = await readerSettings.healMissingFontFilePaths(
        AppStorageArea.customFonts.pathUnder(appDirectory.path),
      );
      if (relocated > 0) {
        debugPrint(
          '[Fushi] init: relocated $relocated stale custom-font path(s) to current custom_fonts dir',
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.healFontPaths', e, stack);
    }
    // Register the user's custom app-wide fonts (every enabled entry, in
    // order — the chain feeds fontFamily + fontFamilyFallback) before first
    // paint so the global theme uses them without a flash. Reuses the
    // settings just loaded above to avoid a second prefs read.
    // 三个字体目标互不依赖，并发解析（同名家族由 AppFontLoader 的在途表去重，
    // 只装一次）；串行三条链 = 首帧前三段可见等待。
    StartupTimeline.mark('reader-settings');
    _warmFontFileHealth(readerSettings);
    final Future<List<String>> appFontsF = AppFontLoader.resolveAndLoadAll(
      readerSettings.appUiFonts,
    );
    // TODO-864: 视频字幕字体同样在首帧前从 videoSubtitle 目标解析。
    final Future<String?> subtitleFontF = AppFontLoader.resolveAndLoad(
      readerSettings.videoSubtitleFonts,
    );
    // 游戏文本字体链也在首帧前解析：否则 texthooker 页面首次打开会先用主题字体
    // 画一帧再跳变（refreshAppFont 要等到用户改设置才跑）。
    final Future<List<String>> gameFontsF = AppFontLoader.resolveAndLoadAll(
      readerSettings.gameLookupFonts,
    );
    // 复习「Fushi 卡片」字体链（[FontTarget.srsCard]）也必须在这里装上：此前首帧前
    // 只解析了上面三条，_srsCardFonts / _srsCardFontFamilies 一直停在空表，直到用户
    // 在字体库里随手改一下（关掉再打开）触发 refreshAppFont 才第一次填上——表现就是
    // 「复习卡面吃掉了字体」。refreshAppFont 填的每个字段 init 都要填（守卫
    // test/models/app_font_init_covers_refresh_guard_test.dart）。
    final List<Map<String, dynamic>> srsCardFonts = <Map<String, dynamic>>[
      for (final Map<String, dynamic> row in readerSettings.srsCardFonts)
        Map<String, dynamic>.of(row),
    ];
    final Future<List<String>> srsCardFontsF = AppFontLoader.resolveAndLoadAll(
      srsCardFonts,
    );
    await Future.wait<Object?>(<Future<Object?>>[
      appFontsF,
      subtitleFontF,
      gameFontsF,
      srsCardFontsF,
    ]);
    _appFontFamilies = await appFontsF;
    _subtitleFontFamily = await subtitleFontF;
    _gameLookupFontFamilies = await gameFontsF;
    _srsCardFonts = srsCardFonts;
    _srsCardFontFamilies = await srsCardFontsF;
    StartupTimeline.mark('fonts');
    ReaderFushiSource.readerSettings = readerSettings;
    _registerPrefMirrors(dictionaryPopupProcess: false);
    // 反馈 kEFPY4cuKZ：作品会话只活在主进程内存里——上次进程被杀时发布的会话已经不存在，
    // 先清掉，再把此后的会话变化发布给 `:popup` 进程 / 悬浮词典（[kWorkProfileSessionPrefKey]）。
    _publishWorkProfileSession();
    WorkProfileScope.instance.addListener(_publishWorkProfileSession);
    WorkProfileScope.instance.writeRevision.addListener(
      _publishWorkProfileSession,
    );

    // Start polling physical controllers on platforms that need it (desktop);
    // start() is a no-op where the engine already delivers gameButton* keys.
    StartupTimeline.mark('work-profile');
    gamepadService.start();

    await Future.wait(<Future<void>>[
      Future.wait(<Future<void>>[
        for (Field field in globalFields)
          for (Enhancement enhancement in enhancements[field]!.values)
            enhancement.initialise(),
      ]),
      Future.wait(<Future<void>>[
        for (QuickAction action in quickActions.values) action.initialise(),
      ]),
      Future.wait(<Future<void>>[
        for (MediaType type in mediaTypes.values)
          for (MediaSource source in mediaSources[type]!.values)
            source.initialise(),
      ]),
    ]);

    // 快捷键注册表已在交出偏好时装好（_adoptLoadedPrefs；BUG-207 的「读到空缓存
    // 回落默认」写不出来了），切 Profile 重放 `shortcuts.registry` 镜像。
    StartupTimeline.mark('enhancements+actions+sources');

    debugPrint('[Fushi] init: search preload (deferred to after first frame)');
    StartupTimeline.mark('shortcuts');
    unawaited(dictionaryLookup.warmUpAfterFirstFrame());
    unawaited(dictionaryMaintenance.runStartupMaintenance());
    // 曲库歌词搜索的本机语料库：延后打开、清掉已下架「我库里的例句」留下的书 / 视频 /
    // 游戏文档（反馈 4S2_J80DfK），再对账歌词、订阅歌词表做增量。
    LibraryCorpusService.instance.start(
      database: _database,
      directory: LibraryCorpusService.directoryUnder(_databaseDirectory.path),
    );
    // 已下架的本机 OCR 模型（约 10 GB 的 CUDA 档）留在磁盘上的目录：设置页与
    // 存储页都没有它的入口了，不清就永远占着空间。幂等、失败只记日志。
    unawaited(deleteRemovedMangaOcrModelDirs());
    // 旧版按「无画面视频」收进视频库的纯音频搬到音乐库（反馈 QAondMh4M5）。按数据
    // 幂等：没有这类行就什么都不做；搬不动的行原样留在视频库，下次启动再试。
    unawaited(_migrateAudioOnlyVideosToMusic());
    // BUG-4245 修复前逐个入库的蓝光流文件行（`BDMV/STREAM/00002.m2ts`）换成正规盘
    // 合集（BUG-5285）。按数据幂等：没有这类行就什么都不做；盘读不出的行留到下次。
    unawaited(_migrateLegacyDiscStreamRows());
    // BUG-6012：旧版「获取各卷封面与横幅」把横幅单独存在 `scraped_banners/`，只有
    // 合集页读；搬进书的背景图（item_images，书详情页 / 首页 / 书架同一份）后删掉
    // 旧目录。按数据幂等：没有旧目录就什么都不做；搬不动的留到下次启动。只读态不搬
    // （刮削层的写入口过同一道只读门）。
    if (!storageReadonly.isReadonly) {
      unawaited(
        BookArtStore.of(
          thumbnailsDirectory,
          database: _database,
        ).migrateLegacyBanners(),
      );
    }
    // 上个进程被杀 / 崩溃留在书库根的导入残留（`.tmp-*` 暂存、`.bak-*` 让位旧树、
    // 拷到一半的半成品）：开库后清一次，不等下一次导入才清（BUG-4841，#3722 c07
    // 遗留）。Android 就地重建拷贝回退期间被杀时，这一步把 bak 还原成完整的书。
    // 每进程只跑一次、失败只记日志；导入入口等的是同一个 Future。
    unawaited(EpubImporter.ensureImportResidueSwept(_database));
    // 媒体服务器剧名合集的存量清理（BUG-5601）：没配同步的设备也清一次。认领 + 清理，
    // 按数据幂等，稳态两次只读探测；失败只记日志，下次同步 / 启动再来。
    unawaited(_healRemoteSeriesCollections());
    // 启动关键路径上的查询都发完了：这时才读查词历史整表（见
    // DictionaryRepository.loadFromDb 的 deferHistory）。
    dictRepo.startDeferredHistoryLoad();
    // 上次离线时没送达服务器的播放 / 收藏：偏好（Subsonic 配置）已就绪，补发一轮（连不上
    // 的条目留着，打开服务器页 / 下一次请求成功时再发）。
    unawaited(MusicServerOfflineQueue.instance.flushAll());
    // 音乐后台补算（响度 / 本地 MV 匹配）的待办就在库里（缺 r128_scanned_at / 缺
    // match_check 的配对），两者按数据幂等：启动消费一轮，不只靠偶发的来源扫描事件——
    // 上一轮被更新交接 / 退出杀掉时，没有下一次扫描就永远不会补上（MV 匹配因此停在
    // 几首整片音轨上、CD 曲目一首没对过）。
    unawaited(musicHost.musicLoudness.schedule());
    unawaited(musicHost.musicVideoAutoMatch.schedule());

    StartupTimeline.mark('post-init-kicks');
    debugPrint('[Fushi] init: DONE');
    // TODO-1260：启动正常跑完，清掉启动步进面包屑（否则下次启动会误报上次 hang）。
    ErrorLogService.instance.clearInitStep();
    _isInitialised = true;
    // 刻意**不加模块门**：这只是给 native 悬浮词典窗注册「查词 / 制卡」回调，
    // 是 app 外取词**能力**而不是查词页入口。用户拍板「关 lookup 只关页面入口，
    // 查词能力全留」，注销回调会让已开着的悬浮窗查不出词、按钮静默失败。
    _setupFloatingDictHandlers();
    // 把查词输入法语言同步给原生查词界面：Android 的悬浮词典 / 弹窗词典搜索框是
    // 原生 EditText，读的是这份持久化值。放这里而不是只在设置页写——用户可能从
    // 备份恢复、或在别的设备改了同步过来，那些路径都不经设置页。
    unawaited(
      LookupImeChannel.persistForNativeSurfaces(effectiveLookupImeLanguage),
    );
    // 已迁移只读态（Fushi 迁移 P1-4）：不再自启互联服务——两版并存时端口
    // 固定必冲突（SyncServerPortInUseException 会打到用户脸上）；老版只保
    // 留「重新导出」通道。
    if (storageReadonly.isReadonly) {
      notifyListeners();
      return;
    }
    // 书类进度与媒体服务器的同步：没有从服务器来的书时只挂表监听，不发请求。
    mediaServerBookSync;
    // 「功能模块」后台自启门（模块被关 = 它专属的后台**下次启动不再拉起**）。
    //
    // 快照只取一次：[moduleVisibility] 每次读都重新合成一个 Set，而下面这一串
    // 是同一帧里的连续判定，取一次既省分配也保证这一批门读的是同一份真值。
    //
    // 这里只判启动。会话中途关模块时：同步例外，由 [setModuleEnabled] →
    // [_applySyncModuleGate] 立刻停（在飞同步协作式取消、定时 / 合集防抖同步不再
    // 开跑，反馈 SJeJd5EEZO）；下载 / 做种等其它后台任务照常跑完，下次启动才不再
    // 拉起。
    final ModuleVisibility modules = moduleVisibility;
    // 同步层的模块门以此为初值（门在 AppModel 装配前默认开，见 [syncModuleGate]）。
    syncModuleGate.setOpen(modules.isEnabled(ModuleId.sync));
    // Start the LAN sync server now if this device holds the hosting role
    // (interconnect on AND host switch on — `interconnect_role.dart`; a stale
    // host flag under a switched-off interconnect no longer brings it up), so it
    // runs app-wide for the whole session instead of only while the sync
    // settings page is on screen (BUG-085). From here on the controller also
    // follows the interconnect master switch. Fire-and-forget: a bind failure
    // is logged and must never break app init.
    // 模块门（sync）：这两条都是「同步与备份 + 互联」专属后台——服务器要绑端口
    // 起发现广播，监听器要挂 DB 订阅并按写入推同步。关掉 sync 模块后不再自启，
    // 代价是本机不再作为互联 host 被别的设备发现/连接，合集增删也不再自动推送。
    if (modules.isEnabled(ModuleId.sync)) {
      if (modules.isEnabled(ModuleId.games)) {
        syncHost.configureGameStreamLibrary();
      }
      unawaited(
        syncHost.syncServerController
            .startIfEnabled()
            .then((FushiServerStartOutcome outcome) {
              if (outcome is FushiServerPortInUse) {
                ErrorLogService.instance.log(
                  'AppModel.startSyncServer',
                  'port ${outcome.port} in use',
                  StackTrace.current,
                );
              } else if (outcome is FushiServerStartError) {
                ErrorLogService.instance.log(
                  'AppModel.startSyncServer',
                  outcome.message,
                  StackTrace.current,
                );
              }
            })
            .catchError((Object e, StackTrace s) {
              ErrorLogService.instance.log('AppModel.startSyncServer', e, s);
            }),
      );
      // 合集变更 → 防抖轻量同步（根修「合集经常没同步」：合集维度原本只搭载在
      // 低频全量 sweep 上，增删合集后长时间不推送）。任何合集表写入都会在防抖
      // 后跑一轮只含合集维度的双通道同步，见 installCollectionsSyncWatcher 文档。
      installCollectionsSyncWatcher(db: database);
    }
    // 刻意**不加模块门**：它是「让任意 yomitan-api 客户端查 Fushi 词典」的查词
    // 能力（端口 19633），开关落在恒在的「设置 → 查词」分类里，且移动端同样可用
    // （browserExtension 模块仅桌面存在）。挂 browserExtension 门会一次犯两个错：
    // 移动端直接失去该服务，桌面端则开关显示「开」而服务不跑。
    if (prefsRepo.fushiApiServerEnabled) {
      // fail-open：自启动的业务失败（端口被占等）绝不阻塞 init、不改开关语义，但必须留痕
      // （BUG-911），与邻居 startSyncServer / refreshBrowserExtensionCopy 一致记日志。原生库
      // 加载失败是 Error，不在这里接，抛到 zone 总出口。
      unawaited(
        browserExtensionHost.startFushiApiServer().onError<Exception>((
          Exception e,
          StackTrace s,
        ) {
          ErrorLogService.instance.log(
            'AppModel.startFushiApiServer.autostart',
            e,
            s,
          );
          // 端口被占：开关已被复位，用户却毫不知情——交给启动提醒弹出说明。
          if (e is SyncServerPortInUseException) {
            browserExtensionHost.fushiApiStartupPortConflict.value = e.port;
          }
        }),
      );
    }
    // BUG-726：桌面端启动时把 <appSupport> 下已解压的浏览器扩展副本刷新到当前内置版本
    // （只在用户装过扩展、指纹不一致时重解压；没装过不落盘）。此前该副本只在手动跑
    // 「安装扩展」助手时写入 → app 升级后磁盘副本永远停在安装当天的旧版，扩展弹窗与
    // app 内弹窗漂移（BUG-621/688 修了也到不了用户浏览器）。fire-and-forget 不阻塞 init。
    // 模块门（browserExtension）：这份磁盘副本只服务「浏览器扩展」管理页的安装
    // 助手，模块关掉后那个页面本身也不存在。关掉后不再刷新副本，也不再算内置指纹
    // （查词响应里的 `extensionBuild` 字段随之省略——扩展模块已关，没有消费者）。
    // 平台判据走 modules（browserExtension 仅桌面），与函数内既有的桌面早退同向。
    if (modules.isEnabled(ModuleId.web)) {
      unawaited(
        browserExtensionHost.refreshBrowserExtensionCopy().catchError((
          Object e,
          StackTrace s,
        ) {
          ErrorLogService.instance.log(
            'AppModel.refreshBrowserExtensionCopy',
            e,
            s,
          );
        }),
      );
    }
    // 刻意**不加模块门**：texthooker 是「连 Textractor / mpv / agent，把收到的
    // 文本拿去查词」的查词能力（不只 galgame），开关同样落在恒在的「设置 → 查词」
    // 分类里，且那个开关自己就直接 start/stop 本管理器——只在启动侧加门会让
    // 「开关是开的但重启后不连」，两处判据当场漂开。
    if (prefsRepo.texthookerEnabled) {
      TexthookerWsClientManager.instance.start(prefsRepo.texthookerUrls);
    }
    // TODO-861③ / BUG-3887 续：接手在途词典下载、check-due 自动更新（前台、静默、不弹错）。
    // fire-and-forget，失败自吞 + 记日志，绝不阻塞 / 中断 app init。
    unawaited(dictionaryMaintenance.resumeAndAutoUpdate());
    // 下载中心：落盘根 / resume 目录 / 续传恢复 / 下载管线（fire-and-forget，绝不
    // 阻塞/中断 init）。模块门（downloads）：关掉后不再自启，管线不跑，已交给后端的
    // 种子下完后等重开模块时由管线对账入库。
    //
    // 门只加在调用点：[startDownloadCenter] 函数体内部顺序敏感（懒建 session、
    // resume 剪枝哨兵），守卫测试按源码顺序扫它，绝不能把判断插进函数中段。
    //
    // BUG（反馈 cliIUL82nf）：启动与「功能模块」开关走同一个入口
    // [ensureDownloadCenterRunning]，模块门也只在那里判一次——以前只有
    // 这里起服务，会话中途打开「浏览」不补跑，内置引擎就一直被判成未就绪。
    unawaited(downloadCenter.ensureDownloadCenterRunning());
    // 推荐包（已下线）遗留包目录的启动收尾：删掉旧版「已导入」打标的残包，再把
    // 阶段对齐磁盘，首页迷你条据此显隐。
    //
    // BUG-2109：它**不能**挂进 `_guardInitIo` 那批启动关键 IO：那层是 12s
    // 硬超时，而删 9.5 GB（外置卡 / FAT32 / 网络盘）超 12s 完全可能 —— 清个残包把
    // 启动干成错误屏。它不是启动关键 IO，放到这里 fire-and-forget。
    unawaited(
      recommendedPackDownloadController.prepareDiskState().catchError((
        Object e,
        StackTrace s,
      ) {
        ErrorLogService.instance.log(
          'AppModel.recommendedPackPrepareDiskState',
          e,
          s,
        );
      }),
    );
    notifyListeners();
    _afterInitialiseWiring.fire();
  }

  /// 三条初始化入口共用的唯一失败边界：按 [outlet] 跑对应的装载步骤，任何失败（含原生库加载失败、
  /// 初始化途中读了没装载的偏好这类编程错误）都交给初始化总出口 [_recordInitFailure]，不再抛
  /// （调用方是启动流程本身，再抛没有人接）。三条入口只有这一个 `try`，lint 的 ready-check 按它计一处。
  Future<void> _runInitialisation(_InitOutlet outlet) async {
    _initOutlet = outlet;
    try {
      switch (outlet) {
        case _InitOutlet.main:
          await _initialiseOnce();
        case _InitOutlet.dictionaryPopup:
          await _initialiseDictionaryPopupSteps();
        case _InitOutlet.srsWriteHost:
          await _initialiseSrsWriteHostSteps();
      }
    } catch (e, stack) {
      _recordInitFailure(outlet, e, stack);
    }
  }

  /// 初始化总出口的唯一落点：三条初始化入口（[initialise] / [initialiseForDictionaryPopup] /
  /// [initialiseForSrsWriteHost]）共用的失败边界 [_runInitialisation] 只调这里。启动链上任何失败——含原生库加载失败
  /// 这类 `Error`（原生库无回退守卫的登记）、也含初始化途中读了还没装载的偏好 / 词典仓库
  /// （`PrefsNotLoadedError`，编程错误）——都落到用户看得见的终态：专屏或「初始化失败」屏，
  /// `_isInitialised` 保持 false，不拿默认值往下跑。调用方是启动流程本身，再抛没有人接（main 早已
  /// runApp，zone 的 onError 只记日志），所以这里不分「该吞 / 该抛」，一律落屏。
  ///
  /// 专屏只有主进程的根组件画（降级 / 库太老 / 库坏了 / 数据根不可用，见 `rootShowsAppShell`）；
  /// `:popup` 与无界面的复习写入宿主只认 [initError]，所以那两条入口的任何失败都记进 [initError]。
  ///
  /// 它是失败出口（`@failureOutlet`）：唯一的调用方 [_runInitialisation] 的 catch-all 体只有一句对它的
  /// 调用、那个 `try` 是所在函数（返回 `Future<void>`）的最后一条语句，lint 的 ready-check 按调用方计
  /// 一处、不按 try 体里的每次访问计（账本里写明落到哪种屏、不给默认值）；新的调用方同样要占额度。
  @failureOutlet
  void _recordInitFailure(_InitOutlet outlet, Object e, StackTrace stack) {
    final String tag = switch (outlet) {
      _InitOutlet.main => 'Fushi',
      _InitOutlet.dictionaryPopup => 'Fushi-popup',
      _InitOutlet.srsWriteHost => 'Fushi-srsWriteHost',
    };
    final String label = switch (outlet) {
      _InitOutlet.main => 'AppModel.initialise',
      _InitOutlet.dictionaryPopup => 'AppModel.popupInit',
      _InitOutlet.srsWriteHost => 'AppModel.srsWriteHostInit',
    };
    if (outlet != _InitOutlet.main) {
      debugPrint('[$tag] init FAILED: $e\n$stack');
      ErrorLogService.instance.log(label, e, stack);
      _initError = '$e';
      notifyListeners();
      return;
    }
    switch (e) {
      case final DataRootUnavailableException unavailable:
        // BUG-815: a custom data root IS configured but is currently unreachable
        // (slow/sleeping/disconnected drive). AppPaths.resolve threw INSTEAD of
        // silently deriving the empty default location — the DB was never opened
        // (no session exists, so retry is a clean re-run). Surface a
        // dedicated "data location unavailable" escape screen (Retry / explicit
        // opt-in-to-default); do NOT set _initError so the generic error screen
        // doesn't shadow it. The real data is untouched on e.configuredPath.
        debugPrint('[$tag] init PAUSED (data root unavailable): $e\n$stack');
        ErrorLogService.instance.log('$label.dataRootUnavailable', e, stack);
        _dataRootUnavailable = unavailable;
      case final FushiDatabaseDowngradeException downgrade:
        // The DB is newer than this build. drift refused to open it WITHOUT
        // touching the file (no DROP / migration ran). Surface a dedicated,
        // non-retryable notice instead of the generic init-error screen, and
        // STOP — never continue init, never delete or rebuild the DB.
        debugPrint('[$tag] init REFUSED (DB downgrade): $e\n$stack');
        ErrorLogService.instance.log('$label.downgrade', e, stack);
        _downgradeError = downgrade;
        _initError = '$e';
      case final UnsupportedLegacySchemaException legacy:
        // 库比本版本能升级的下限还老（低于最低 schema 门槛，或只有改名前的
        // hibiki.db）。开库在任何迁移语句之前被拒，文件原样保留。与降级同理：专屏、
        // 不重试、不继续 init、绝不删库重建。
        debugPrint('[$tag] init REFUSED (legacy schema): $e\n$stack');
        ErrorLogService.instance.log('$label.legacySchema', e, stack);
        _legacySchemaError = legacy;
        _initError = '$e';
      case final PreUpgradeSnapshotNoSpaceException noSpace:
        // 升级前要先拍更新前还原点，卷写满了拍不下：拒绝升级、库原样不动。与开库时卷写满
        // 同一块「空间不足」专屏（腾出空间后重试），绝不引导恢复备份 / 清数据。
        debugPrint('[$tag] init REFUSED (no space for restore point): $e');
        ErrorLogService.instance.log('$label.restorePointNoSpace', e, stack);
        _unrecoverableDbError = FushiDatabaseUnrecoverableException(
          dbPath: noSpace.dbFilePath,
          cause: noSpace,
          kind: FushiDatabaseFailureKind.insufficientSpace,
        );
        _initError = '$e';
      case final FushiDatabaseUnrecoverableException unrecoverable:
        // TODO-905: the WAL/sidecar recovery ladder already ran inside the open
        // path and exhausted — the main fushi.db is corrupt. Surface a dedicated,
        // actionable notice (restore backup / clear data) instead of looping the
        // generic Retry button forever against the same un-openable file.
        debugPrint('[$tag] init FAILED (DB unrecoverable): $e\n$stack');
        ErrorLogService.instance.log('$label.unrecoverableDb', e, stack);
        _unrecoverableDbError = unrecoverable;
        _initError = '$e';
      default:
        debugPrint('[$tag] init FAILED: $e\n$stack');
        ErrorLogService.instance.log(label, e, stack);
        _initError = '$e';
    }
    notifyListeners();
  }

  Future<void> initialiseForDictionaryPopup() async {
    if (_isInitialised) {
      debugPrint(
        '[Fushi-popup] init: already initialised, '
        'refreshing prefs if changed',
      );
      // TODO-855: only do the expensive full reload when the main app actually
      // mutated a preference / switched profile since the last lookup; a cheap
      // single-row DB version read gates it.
      await popupDictionary.refreshForWarmDictionaryPopup();
      return;
    }
    // 一进来就标记：下面的词典装载（BUG-5489 文件状态判定）要知道自己在 `:popup` 进程里，
    // 不去写主进程那份数据位置取证环。
    popupDictionary.markDictionaryPopupProcess();
    await _runInitialisation(_InitOutlet.dictionaryPopup);
  }

  /// [initialiseForDictionaryPopup] 的装载步骤；失败由 [_runInitialisation] 交给初始化总出口。
  Future<void> _initialiseDictionaryPopupSteps() async {
    debugPrint('[Fushi-popup] init: PackageInfo + DeviceInfo');
    _packageInfo = await PackageInfo.fromPlatform();
    _mediaTrackingAppVersion = _packageInfo.version;

    debugPrint('[Fushi-popup] init: directories');
    await _refuseWhileDataRootMoveUnfinished();
    await _prepareRuntimeDirectories();

    debugPrint('[Fushi-popup] init: Drift database');
    // TODO-905 D3: the :popup process must NOT delete a poisoned -wal/-shm
    // sidecar (the main process owns recovery); it backs off on IOERR.
    final DatabaseSession session = await _openDatabaseSession(
      FushiDatabase.open(
        _databaseDirectory.path,
        access: StorageWriteAccess.gated(_storageReadonlyWithNotices),
        hostContext: AppDatabaseHostContexts.live,
        isMainProcess: false,
      ),
      label: 'popup',
      srs: (isMainProcess: false, beforePrimaryOpen: null),
    );

    final PreferencesRepository loadedPrefs = PreferencesRepository(_database);
    await loadedPrefs.loadFromDb();
    _adoptLoadedPrefs(loadedPrefs);
    // 外观（主题 + 壁纸色板 + 界面语言）只依赖偏好，紧跟偏好加载就位并通知
    // [isAppearanceReady]：第二块屏面板等它再画第一帧带主题的界面，不先用默认
    // 种子色画几秒（其余初始化——词典、语言引擎、快捷键——还要一两秒）。
    populateLanguages();
    populateLocales();
    LocaleSettings.setLocaleRaw(appLocale.toLanguageTag());
    // The popup process always runs this full branch (separate :popup
    // process, _isInitialised starts false). PopupDictApp.build() reads
    // appModel.theme/darkTheme/themeMode which delegate to themeNotifier,
    // so it MUST be constructed here exactly as in initialise() — otherwise
    // the late final throws LateInitializationError (HBK-AUDIT-003).
    final Directory pageBackdropDir =
        await ThemeNotifier.resolvePageBackdropImageDirectory();
    themeNotifier = ThemeNotifier(_database, () => textTheme)
      ..usePageBackdropImageDirectory(pageBackdropDir);
    themeNotifier.onPreferencesLoaded();
    _forwardThemeChanges(session);
    // 默认主题 `system-theme` 取 Android 壁纸色板；这个进程（:popup / 第二块屏
    // 面板）不跑主进程 initialise，不在这里取就退回种子色，副屏 / 弹窗和主屏
    // 配色对不上。
    await refreshSystemPalette();
    _appearanceReady = true;
    notifyListeners();
    // 同主进程：Anki 设置改读 Drift（:popup 与悬浮词典是另外的进程 / engine，
    // SP 缓存看不到主 app 的修改），之后才做读设置的后端选择。本进程绝不改 SP。
    await installDriftAnkiSettingsStore(() => _database);
    await platformServices.init();
    await installAppNetworkBindings();
    // BUG-1647：同主进程路径，替换前取消旧实例可能挂起的重试定时器。
    _mediaTrackingServiceSlot.replace(session, _buildMediaTrackingService);

    // 系统语音兜底（「朗读声音」里的系统语音预设拿不到 AppModel）按已装词典
    // 的词头语言定语言：现读，词典增删即时生效（BUG-3669）。
    systemTtsDictionaryLanguages = () => installedDictionarySourceLanguages;
    // 制卡抽取并发按低内存模式现算（引擎不持有 AppModel）。
    ImmersionMiningEngine.lowMemoryModeReader = () => prefsRepo.lowMemoryMode;
    await dictRepo.loadFromDb();
    // 偏好变化转发在词典装载之后接上（同主进程）：转发的监听器（作品查词视图的装载集合）
    // 读词典，装载前的变化由上面的整表装载覆盖。
    _forwardPreferenceChanges(session);
    // 同主进程：全局「远程查词」并入每台 host 的开关（幂等，主进程先跑过就是
    // no-op）。更新后第一次查词可能先拉起弹窗进程，不能只靠主进程迁移。
    if (await loadedPrefs.settleRemoteLookupHostSwitches(
      SyncRepository(_database),
    )) {
      await dictRepo.reloadRemoteDictionaries();
    }
    // 本进程没有目录服务：后台再探测由查词客户端自己做（BUG-4692），判死的 host
    // 不在查词路径上重付连接超时。
    await dictionaryLookup.attachPopupReachabilityProbe();

    mediaHistoryRepo = MediaHistoryRepository(_database);
    await mediaHistoryRepo.loadFromDb();

    _browserDirectory = Directory(
      AppStorageArea.browser.pathUnder(appDirectory.path),
    );
    _thumbnailsDirectory = Directory(
      AppStorageArea.thumbnails.pathUnder(appDirectory.path),
    );
    _dictionaryResourceDirectory = Directory(
      EngineStorageArea.dictionaryResources.pathUnder(appDirectory.path),
    );
    _dictionaryImportWorkingDirectory = Directory(
      AppStorageArea.dictionaryImportWorking.pathUnder(appDirectory.path),
    );
    _exportDirectory = await prepareExportDirectory();
    _alternateExportDirectory = _exportDirectory;
    _webArchiveDirectory = Directory(
      AppStorageArea.webArchive.pathUnder(appDirectory.path),
    );

    await Future.wait(<Future<void>>[
      thumbnailsDirectory.create(recursive: true),
      dictionaryImportWorkingDirectory.create(recursive: true),
      dictionaryResourceDirectory.create(recursive: true),
    ]);
    await purgePendingDictionaryDeletes(dictionaryResourceDirectory);
    await dictionaryLookup.reloadEngine();

    _localAudioSlot.replace(
      session,
      () => LocalAudioManager(
        prefsRepo: loadedPrefs,
        databaseDirectory: _databaseDirectory,
      ),
    );
    _fileExportManager = FileExportManager(
      exportDirectory: _exportDirectory,
      alternateExportDirectory: _alternateExportDirectory,
    );
    await _prepareLocalAudioForPlayback();

    // 词形变化语法说明的译文表跟界面语言走（BUG-2038）。装的是一张内存查表，
    // 与词典引擎里那份英文 transforms JSON 无关，所以放在引擎初始化之后也没问题。
    unawaited(applyTransformDescriptionLocale(appLocale.toLanguageTag()));
    populateMediaTypes();
    populateMediaSources();
    populateDictionaryFormats();
    populateEnhancements();

    await Future.wait(<Future<void>>[
      JapaneseLanguage.instance.initialise(),
      ReaderFushiSource.instance.initialise(),
      Future.wait(<Future<void>>[
        for (Field field in globalFields)
          for (Enhancement enhancement in enhancements[field]!.values)
            enhancement.initialise(),
      ]),
    ]);

    // 弹窗内的「上/下一个词条」（Alt+滚轮）等绑定由 popup_settings_injection 从
    // shortcutRegistry 注入给 popup.js：注册表在交出偏好时已装好（_adoptLoadedPrefs）。

    // 反馈 kEFPY4cuKZ：主进程正打开一部带作品级配置的作品时，本进程的查词 / 制卡 / 主题
    // 按同一份作品配置生效（镜像进本 isolate 的 [WorkProfileScope]）。
    _registerPrefMirrors(dictionaryPopupProcess: true);
    await mirrorMainProcessWorkSession();

    debugPrint('[Fushi-popup] init: DONE');
    _isInitialised = true;
    notifyListeners();
  }

  /// 从偏好派生、活在本模型或进程单例上的状态，登记成 [PrefMirror]（架构重构 F4）。
  ///
  /// 「偏好整体换了一份」只有一个事件（[PrefsSnapshotReplaced]）：切 Profile、设置同步导入、
  /// 别的进程改过（`:popup` 热复用）、作品叠加层进出、备份恢复都经 [PrefsCore] 的同一条管线，
  /// 按登记顺序重放 [AppPrefMirror] 里的每一份。这里**不是**「切 Profile 要刷新谁」的名单：
  /// 新增一份派生状态就在登记表里加一个值，哪个来源触发都会被重放，没有哪条切换路径需要
  /// 记得它。
  /// （偏好仓库 / 主题 / 媒体源 / 阅读器设置本身不存副本，不在这里；统计日界、弹幕配置由
  /// 偏好仓库登记，主题由 [ThemeNotifier] 自己登记。）
  void _registerPrefMirrors({required bool dictionaryPopupProcess}) =>
      registerAppPrefMirrors(
        prefsRepo.core,
        dictionaryPopupProcess: dictionaryPopupProcess,
        applyOf: _prefMirrorApply,
      );

  /// [AppPrefMirror] 每个值的推导函数。穷尽 `switch`：登记表里加一份镜像，这里不补就编不过。
  AppPrefMirrorApply _prefMirrorApply(AppPrefMirror mirror) => switch (mirror) {
    AppPrefMirror.navRailExpanded =>
      (_) => navRailExpandedNotifier.value = prefsRepo.navRailExpanded,
    AppPrefMirror.ankiBackendSelection =>
      (_) => platformServices.restoreAnkiBackendSelection(),
    AppPrefMirror.shortcutsRegistry => (_) => loadShortcutRegistry(
      shortcutRegistry,
      prefsRepo.core,
      defaultTargetPlatform,
    ),
    AppPrefMirror.dictionaryMetadataFollowsProfile =>
      (_) => reloadDictionariesFromDb(),
    AppPrefMirror.workSessionMirrorMainProcess =>
      (_) => mirrorMainProcessWorkSession(),
    // 作品会话进出只换登记，没有新的临时引用要迁移：直接重绑。
    AppPrefMirror.localAudioNativeLibraryHandle =>
      (PrefsSnapshotCause? cause) => cause == PrefsSnapshotCause.workOverlay
          ? localAudioManager.bindForNativeHandler()
          : _prepareLocalAudioForPlayback(),
    AppPrefMirror.appFontChains => (_) async {
      await refreshAppFont();
      final AudiobookSession audiobook = audiobookHost.audiobookSession;
      if (audiobook.isActive && prefsRepo.showFloatingLyric) {
        await audiobook.applyFloatingLyricStyle();
      }
    },
    // 装载集合没变（多数情况：作品配置开着的是激活配置的子集；弹窗进程每次镜像会话写入）
    // 就不动引擎、不清缓存（查词缓存键带视图命名空间）。变了就在这里等引擎装完（装载在引擎
    // isolate 里）；按旧集合算出的结果装完后一并作废（与词典开关切换走 `_onCacheRebuild`
    // 清缓存同口径）。
    AppPrefMirror.dictionaryLookupViewLoadSet => (_) async {
      if (await dictionaryLookup.rescheduleForLookupView()) {
        await FushiDicts.loadPendingAsync();
        dictRepo.clearDictionaryResultsCache();
      }
    },
  };

  // ── sync pref helpers (delegated to PreferencesRepository) ──────────

  // _bindLocalAudioDbForNativeHandler moved to LocalAudioManager.bindForNativeHandler

  // _rowToDictionary, _dictionaryToCompanion, _persistDictionary
  // moved to DictionaryRepository.

  // ── Theme delegates (logic moved to ThemeNotifier) ──────────────────

  /// 自定义条目在当前系统取色 / 纯黑 / 墨水屏下的配色（编辑页预览与设置色卡）。
  /// 走 [theme_notifier.buildCustomThemeEntryColorScheme] 同一条解析链，
  /// 全局状态取本门面的 getter——UI 只跟 AppModel 说话，不穿透到
  /// [themeNotifier]。
  ColorScheme buildCustomThemeColorScheme(
    CustomThemeEntry entry,
    Brightness brightness,
  ) => theme_notifier.buildCustomThemeEntryColorScheme(
    entry,
    brightness,
    einkMode: themeNotifier.einkMode,
    pureBlack: themeNotifier.pureBlackDark,
    systemPrimaryColor: themeNotifier.systemPrimaryColor,
  );

  /// 全 app 唯一的全刷计数器：小说 / 漫画阅读器翻页时调 `notePageTurn`，根
  /// Stack 顶层的 [EinkFullRefreshHost] 画黑屏闪刷。设置每次翻页现读。
  late final EinkFullRefreshController einkFullRefresh =
      EinkFullRefreshController(
        settings: () => (
          interval: prefsRepo.einkFullRefreshInterval,
          method: prefsRepo.einkFullRefreshMethod,
        ),
        device: AndroidEinkRefresh.instance,
      );

  // targetLanguage getter 已删（2026-07-26，用户指令）：它恒返回
  // JapaneseLanguage.instance，是个假装可配置的间接层（语言选择从未有 UI，
  // en/zh 子类与 setter 已于 2026-06-05 删除）。日语专属功能（振假名/音高/
  // 字体/字幕语言码/helloWorld 预热等）现直接引用 JapaneseLanguage.instance。
  // 注意：查词流水线语言无关（18 语言变换表全量加载是有意设计），从不经过
  // 这个概念。守卫：test/models/target_language_removed_guard_test.dart。

  /// Get the last selected dictionary format from persisted preferences.
  DictionaryFormat get lastSelectedDictionaryFormat {
    String firstDictionaryFormatName = dictionaryFormats.values.first.uniqueKey;
    String lastDictionaryFormatName = prefsRepo.prefOf<String>(
      'last_selected_dictionary_format',
      firstDictionaryFormatName,
    );

    // 存的格式名可能已不存在（旧版本写的、外部导入的设置）：退回第一个格式。
    return dictionaryFormats[lastDictionaryFormatName] ??
        dictionaryFormats.values.first;
  }

  /// Get the current app locale from persisted preferences.
  /// Defaults to system locale if supported, otherwise en-US.
  @override
  Locale get appLocale {
    final String? saved = readWithoutSubscribing(
      '切界面语言会重挂整棵树（见 setAppLocale），每个页面都从头建',
      () => prefsRepo.prefOrNull<String>('app_locale'),
    );
    if (saved != null && saved.isNotEmpty && locales.containsKey(saved)) {
      return locales[saved]!;
    }

    // Match system locale to available locales.
    final systemLocale = PlatformDispatcher.instance.locale;
    final systemTag = systemLocale.toLanguageTag();
    if (locales.containsKey(systemTag)) {
      return locales[systemTag]!;
    }
    // Try language-only match (e.g. "zh" matches "zh-CN").
    for (final entry in locales.entries) {
      if (entry.value.languageCode == systemLocale.languageCode) {
        return entry.value;
      }
    }

    return locales.values.first;
  }

  /// Persist a new app locale in preferences and switch the UI language.
  ///
  /// Desktop (TODO-960): live hot-reload, **never** restart the process. The
  /// desktop restart path (`Process.start(detached) + exit(0)`) races the
  /// Windows single-instance mutex (`windows/runner/main.cpp`): the freshly
  /// spawned process reaches `CreateMutexW` before the old process has called
  /// `exit(0)`, gets `ERROR_ALREADY_EXISTS`, fronts the old window then
  /// `return EXIT_SUCCESS` (self-terminates) — moments later the old process
  /// also exits, leaving no process at all (app closes, never reopens). So on
  /// desktop we mutate [LocaleSettings] in place and [notifyListeners]; because
  /// the bulk of the UI reads the global Method A `t` (which does NOT rebuild
  /// on a [LocaleSettings] change by itself), the root widget tree is
  /// additionally remounted via a locale-keyed [Key] at [main]'s
  /// [TranslationProvider] (see `_FushiReaderAppState.build`).
  ///
  /// Mobile (Android/iOS) keeps the native restart path (`restart_app` plugin
  /// rebuilds the Activity/scene — no mutex race). The data-root migration
  /// path still restarts on every platform via its own call site
  /// (`data_root.part.dart`), and is intentionally unaffected by this method.
  Future<void> setAppLocale(String localeTag) async {
    await prefsRepo.setPref('app_locale', localeTag);
    LocaleSettings.setLocaleRaw(localeTag);
    // 语法说明译文表即时换掉：不重启的桌面端也要跟着变（BUG-2038）。
    await applyTransformDescriptionLocale(localeTag);
    if (isDesktopPlatform) {
      // 刮削资料语言默认跟随界面语言，而下载导入那条刮削链的配置在建管线时
      // 冻结（BUG-2454）：不重建，桌面端换完界面语言后新下载的作品仍按旧语言
      // 刮削，直到重启。移动端走下面的整 app 重启，不需要。
      await downloadCenter.reloadVideoDownloadPipelineRuntime();
      notifyListeners();
      return;
    }
    // 语言已经换好；有任务在跑而用户不想中断时不重启，已经画出来的页面下次打开再变。
    if (platformServices.lifecycle.supportsRestart &&
        await UserExitGate.confirmExit()) {
      await platformServices.lifecycle.restartApp();
    } else {
      notifyListeners();
    }
  }

  /// Persist a new last selected dictionary format. This is called when the
  /// user changes the import format in the dictionary menu.
  Future<void> setLastSelectedDictionaryFormat(
    DictionaryFormat dictionaryFormat,
  ) async {
    String lastDictionaryFormatName = dictionaryFormat.uniqueKey;
    await prefsRepo.setPref(
      'last_selected_dictionary_format',
      lastDictionaryFormatName,
    );
  }

  /// 显式全局广播（= 本 model 的 `notifyListeners`，对外可调用）。
  ///
  /// 给「写入方**刻意**不广播、但某个调用点确实需要全局刷新」的路径用：遮蔽模式两个
  /// setter 为了不让高频快捷键重建整个 app 而不广播（见
  /// [PreferencesRepository.setVideoSubtitleObscureMode]），从全局设置页改时由
  /// `setVideoSubtitleObscureModeDual` 显式补这一次。不要拿它当「顺手刷一下 UI」的
  /// 万能锤——每次调用都会重建所有 watch [appProvider] 的 widget。
  void notifyPreferencesChanged() => notifyListeners();

  Future<void> setVideoResumeMode(VideoResumeMode value) async {
    await prefsRepo.setVideoResumeMode(value);
    notifyListeners();
  }

  /// 各自动下载路径共用的对齐钩子（开关每次调用现读，见
  /// [gatedAutomaticSubtitleAligner]）。
  @override
  late final AutomaticSubtitleAligner alignDownloadedSubtitle =
      gatedAutomaticSubtitleAligner(
        () => prefsRepo.subtitleReferenceSyncEnabled,
      );

  /// [youtubeQualityTargetHeight] 的解析器形参形态（0 → null=默认策略）。
  int? get youtubeQualityTargetHeightOrNull {
    final int h = prefsRepo.youtubeQualityTargetHeight;
    return h > 0 ? h : null;
  }

  /// 按窗口宽度取当前生效的按钮布局（< [kReaderControlCompactWidth] 用窄窗那份）。
  ReaderControlLayout readerControlLayoutFor({required bool compact}) => compact
      ? prefsRepo.readerCompactControlLayout
      : prefsRepo.readerControlLayout;

  /// 值没变直接返回：字幕搜索 / 合集面板在「输入框与面板打开时的 key 不同」时每次
  /// 搜索都会调到这里（面板的初始 key 不随保存刷新），按原值重建一遍下载管线运行时
  /// 与查字幕 registry 纯属浪费（BUG-4973）。
  Future<void> setJimakuApiKey(String key) async {
    if (key == prefsRepo.jimakuApiKey) return;
    await prefsRepo.setJimakuApiKey(key);
    await downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  Future<void> setJimakuEnabled(bool value) async {
    await prefsRepo.setJimakuEnabled(value);
    await downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  /// 首选字幕语言标签（`ja` / `zh-Hant` …；`''` = 未知，不猜）：字幕工作台默认语言 >
  /// 默认内容语言（[resolveSubtitleLanguageTarget]，与播放器挑字幕同一条链，只是没有单个
  /// 视频的证据）。来源扫描与「导入视频」对话框自动挂同名字幕都按它排序。
  String get preferredSubtitleLanguageTag =>
      resolveSubtitleLanguageTarget(
        explicitSubtitlePreference: prefsRepo.jimakuDefaultLanguage,
        globalDefaultContentLanguage: defaultContentLanguage,
      )?.tag ??
      '';

  /// 默认内容语言（`''` = 未设置）。见 [PreferencesRepository.defaultContentLanguage]。
  @override
  String get defaultContentLanguage => prefsRepo.defaultContentLanguage;

  Future<void> setJimakuDefaultLanguage(String langCode) async {
    await prefsRepo.setJimakuDefaultLanguage(langCode);
    await downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  Future<void> setVideoSubtitleBackfillAfterScrape(bool enabled) async {
    await prefsRepo.setVideoSubtitleBackfillAfterScrape(enabled);
    notifyListeners();
  }

  Future<void> setVideoSubtitleAutoUploadToHost(bool enabled) async {
    await prefsRepo.setVideoSubtitleAutoUploadToHost(enabled);
    notifyListeners();
  }

  /// 与 [setJimakuEnabled] 同范式：落 pref 后重建下载流水线运行时（字幕 registry
  /// 按开关注册 provider），不重启即生效。
  Future<void> setVideoSubtitleAjattEnabled(bool enabled) async {
    await prefsRepo.setVideoSubtitleAjattEnabled(enabled);
    await downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  /// 楽天ブックス书籍检索凭据（书籍刮削弹窗 / 控制通道据此决定楽天源是否可用）。
  RakutenBooksCredentials get bookScrapeRakutenCredentials =>
      RakutenBooksCredentials(
        applicationId: prefsRepo.bookScrapeRakutenApplicationId,
        accessKey: prefsRepo.bookScrapeRakutenAccessKey,
      );

  /// 与 [setJimakuApiKey] 同范式：落 pref 后重建下载流水线运行时。
  Future<void> setVideoSubtitleSubdlApiKey(String key) async {
    await prefsRepo.setVideoSubtitleSubdlApiKey(key);
    await downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  Future<void> setVideoSubtitleSubdlEnabled(bool enabled) async {
    await prefsRepo.setVideoSubtitleSubdlEnabled(enabled);
    await downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  /// 默认字幕语言归一成语言选择器用的 `String?`（`''`/空白 → null = 不限）。
  /// 三个 Jimaku 界面（字幕对话框 / 番剧下载 / 批量匹配）共用同一兜底。
  ///
  String? get jimakuDefaultLanguageOrNull {
    final String code = prefsRepo.jimakuDefaultLanguage.trim();
    return code.isEmpty ? null : code;
  }

  // galgame 窗口超分**每游戏一档**（BUG-1191），存 `galgames.upscaling_mode`，
  // 读写走 [galgameRepo]。这里刻意不再有全局 getter/setter —— 留着一个全局值就会
  // 有人接回去用，然后两份真值慢慢漂开。

  /// 下载发现链路（AniList / Nyaa / Torznab / Jimaku / OpenSubtitles）共用的
  /// client：全应用同一个代理出口 + 这条链路特有的 10s 建连超时。
  ///
  /// 没有独立的代理配置：出口由 `app_proxy.dart` 统一解析，用户手填值就是系统
  /// 设置里那一项（`update_custom_proxy`），`findProxy` 请求时现读，所以改了
  /// 代理不需要重建下载管线里持有的长活 client。
  ///
  /// 仍返回 `Future` 是为了不动十几个 `await` 调用点和测试替身的签名；构造本身
  /// 是同步的。
  @override
  Future<http.Client> createDownloadHttpClient() async =>
      createAppHttpIoClient(connectionTimeout: kDownloadConnectionTimeout);

  /// 漫画下载服务（懒建，app 生命周期常驻；设计稿 2026-09-12 §4）：在线章节 +
  /// mokuro.moe 整卷共用一张任务表、一个 worker。
  ///
  /// 作品页 / 阅读器 / mokuro 目录页只负责 enqueue；worker 在 [startMangaDownloads]
  /// （HomePage 就绪后）才开始消费，之前入队的任务留在表里等着。关库 / 切 Profile
  /// 时随本代 [DatabaseSession] 销毁。书架页监听
  /// [MangaDownloadService.mokuroImportedCount] 增量刷新书列表。
  late final OwnedSlot<MangaDownloadService> _mangaDownloadServiceSlot =
      OwnedSlot<MangaDownloadService>(
        'mangaDownloadService',
        (MangaDownloadService service) => service.dispose(),
      );
  MangaDownloadService get mangaDownloadService =>
      _mangaDownloadServiceSlot.obtain(
        _ownerScope,
        () => MangaDownloadService(
          database: database,
          serviceFor: onlineSourcesHost.onlineMangaLibraryService,
          onChapterDownloaded: _autoOcrDownloadedMangaChapter,
          mokuroDownloader: switch (mihonFeature.orNull) {
            null => null,
            final MihonFeature feature =>
              () => feature.createMokuroVolumeDownloader(
                baseUrl: prefsRepo.mangaOnlineCatalogBaseUrl,
              ),
          },
        ),
      );

  /// 「重新入库」扫描器（懒建；与 [mangaDownloadService] 同生命周期，关库 / 切
  /// Profile 时随本代 [DatabaseSession] 一并丢弃）。下载页任务 tab
  /// 从这里取，不自己按数据库 new。
  late final OwnedSlot<OnlineMangaReshelf> _onlineMangaReshelfSlot =
      OwnedSlot<OnlineMangaReshelf>(
        'onlineMangaReshelf',
        (OnlineMangaReshelf _) {},
      );
  OnlineMangaReshelf get onlineMangaReshelf => _onlineMangaReshelfSlot.obtain(
    _ownerScope,
    () => OnlineMangaReshelf(database: database),
  );

  /// 启动章节下载 worker：复位上次进程死亡留下的 `running` 行并开始消费。幂等。
  ///
  /// 同一时机挂上「导入后自动识别文字」的入库事件订阅（[_autoOcrImportedManga]）：
  /// 它同样要 navigator 的 context 装配引擎。订阅不握库连接（事件到了才读当前
  /// [database]），挂在进程级上，切 Profile 不用重挂。
  Future<void> startMangaDownloads() {
    _mangaImportAutoOcrSlot.obtain(
      _processLifetime,
      () => MangaImportEvents.imported.listen(
        (MangaImportedEvent imported) =>
            unawaited(_autoOcrImportedManga(imported)),
      ),
    );
    return mangaDownloadService.start();
  }

  late final OwnedSlot<StreamSubscription<MangaImportedEvent>>
  _mangaImportAutoOcrSlot = OwnedSlot<StreamSubscription<MangaImportedEvent>>(
    'mangaImportAutoOcr',
    (StreamSubscription<MangaImportedEvent> imports) => imports.cancel(),
  );

  /// 入库事件钩子（[MangaImportEvents]，所有漫画导入入口共用）：偏好
  /// [PreferencesRepository.mangaImportAutoOcr] 开着时给新卷排后台整卷 OCR
  /// （导入方声明识别自理的卷除外，见 [MangaImportedEvent.ocrOwner]）。
  /// 装配方式与 [_autoOcrDownloadedMangaChapter] 相同：订阅在初始化完成后才挂
  /// （[startMangaDownloads]），偏好直接读；拿不到 navigator context 就记日志跳过；
  /// 排队 / 识别的运行期失败只记日志，导入本身已经完成、不受影响。
  Future<void> _autoOcrImportedManga(MangaImportedEvent imported) async {
    if (!prefsRepo.mangaImportAutoOcr) return;
    final String? bookLanguage = (await database.getEpubBook(
      imported.bookKey,
    ))?.language;
    final BuildContext? context = navigatorKey.currentContext;
    if (context == null || !context.mounted) {
      ErrorLogService.instance.log(
        'MangaImportAutoOcr.noContext ${imported.bookKey}',
        StateError('No navigator context to assemble OCR engines'),
        StackTrace.current,
      );
      return;
    }
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    final MangaOcrWizardEngines engines = resolveMangaOcrWizardEngines(
      context: context,
      db: database,
      bookLanguage: bookLanguage,
    );
    final MangaOcrEnginePreference preference =
        MangaOcrEnginePreferenceKey.fromKey(prefsRepo.mangaOcrEnginePreference);
    final String? lensLanguage = prefsRepo.mangaOcrLanguageFor(
      bookLanguage: bookLanguage,
    );
    try {
      await runAutoMangaOcrForImportedBook(
        database: database,
        imported: imported,
        engines: engines,
        registry: container.read(mangaOcrJobRegistryProvider),
        preference: preference,
        lensLanguage: lensLanguage,
        resolveLanguage: (String? lang) =>
            prefsRepo.mangaOcrLanguageFor(bookLanguage: lang),
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaImportAutoOcr ${imported.bookKey}',
        error,
        stack,
      );
    }
  }

  /// `auto_ocr` 的完成钩子：解析引擎并经注册表排整卷 OCR。
  ///
  /// 引擎装配（`resolveMangaOcrWizardEngines`）要一个能拿到 `ProviderContainer`
  /// 的 context——注册表和 OCR 服务都是 Riverpod 单例。这里用全局 [navigatorKey]
  /// 的 context；拿不到（app 还没起完 / 正在拆栈）就跳过并记日志，下载本身不受
  /// 影响。**刻意不 await 排队**：同书上一章还在识别时 `enqueue` 要等它结束，
  /// 让下载 worker 卡在这里等一个几分钟的 OCR 毫无道理。
  Future<void> _autoOcrDownloadedMangaChapter(
    MangaDownloadedChapter chapter,
  ) async {
    final String? bookLanguage = (await database.getEpubBook(
      chapter.bookKey,
    ))?.language;
    final BuildContext? context = navigatorKey.currentContext;
    if (context == null || !context.mounted) {
      ErrorLogService.instance.log(
        'MangaDownloadAutoOcr.noContext ${chapter.bookKey}',
        StateError('No navigator context to assemble OCR engines'),
        StackTrace.current,
      );
      return;
    }
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    final MangaOcrWizardEngines engines = resolveMangaOcrWizardEngines(
      context: context,
      db: database,
      bookLanguage: bookLanguage,
    );
    unawaited(
      runAutoMangaOcrForDownloadedChapter(
        chapter: chapter,
        engines: engines,
        registry: container.read(mangaOcrJobRegistryProvider),
        preference: MangaOcrEnginePreferenceKey.fromKey(
          prefsRepo.mangaOcrEnginePreference,
        ),
        lensLanguage: prefsRepo.mangaOcrLanguageFor(bookLanguage: bookLanguage),
      ).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          ErrorLogService.instance.log(
            'MangaDownloadAutoOcr ${chapter.bookKey}',
            error,
            stack,
          );
        },
      ),
    );
  }

  /// 视频文件技术规格缓存（v95，懒建）：库页卡片的清晰度/HDR 角标与作品详情页的
  /// 规格表共用一份，跨页面存活以免来回切页反复 ffprobe。
  ///
  /// **刻意不接 `addListener(notifyListeners)`**：它每探完一个文件就通知一次（滚一屏
  /// 几十次），转发成 AppModel 的全局通知会让每个页面都把自己订的状态重算一遍，整体
  /// 订阅的页面还要跟着重建。消费方走 [videoSpecsProvider] 单独订阅，重建面收敛到卡片子树。
  ///
  /// 实例与**当时那个 [FushiDatabase] 连接**绑定：getter 每次比对身份，`_database`
  /// 被换掉（数据根迁移、切 Profile、恢复备份、`retryInitialise` 都会 close/reopen）
  /// 就地重建一个。
  ///
  /// **不能靠「每条关库路径都记得清掉它」**：那是一条要靠人肉枚举维护的不变式，已经
  /// 漏过一次（`retryInitialise` 里只清了 `_galgameRepo`）。漏掉的后果不是崩溃而是
  /// 静默退化——服务仍绑着已关闭的连接，读写全被 prime/_probeAndStore 的 try 吞成
  /// debugPrint，表现为「每次滚动都重探、永远不落库」。身份比对把它变成结构保证。
  late final OwnedSlot<VideoSpecsService> _videoSpecsServiceSlot =
      OwnedSlot<VideoSpecsService>(
        'videoSpecsService',
        (VideoSpecsService service) => service.dispose(),
      );

  VideoSpecsService get videoSpecsService => _videoSpecsServiceSlot.obtain(
    _ownerScope,
    () => VideoSpecsService(database),
  );

  /// 订阅自动下载的生产入队口（[OnlineSourcesHost] 五个运行时的书架服务共用，不管新章是后台
  /// 探针还是作品页刷出来的都走这里）。`auto_ocr` 取作品页 chip 的持久值。
  @override
  Future<void> enqueueSubscribedMangaChapters(
    OnlineMangaLibraryEntry entry,
    List<OnlineMangaChapter> chapters,
  ) => mangaDownloadService.enqueueChapters(
    entry: entry,
    chapters: chapters,
    autoOcr: prefsRepo.mangaDownloadAutoOcr,
  );

  /// 视频库新集的后台探针（[OnlineSourcesHost.updateProbes] 的 videoEpisode 一行）。
  @override
  Future<void> probeVideoLibraryUpdates(
    UpdateFeedService feed, {
    required MihonExtensionHost? animeManager,
  }) => runVideoLibraryUpdateProbe(
    database: database,
    feed: feed,
    loadMediaServers: SyncRepository(database).getMediaServers,
    animeManager: animeManager,
  );

  @override
  ResourceScope get databaseOwnerScope => _ownerScope;

  @override
  Future<void> runHostStep(V183HostStepId id) => _runHostStep(id);

  /// 有声书「转录后入库」队列（懒建，app 生命周期常驻；落盘在数据库目录旁，
  /// 重启后未完成的任务从断点续跑）。
  @override
  AudiobookTranscribeImportQueue get audiobookTranscribeImportQueue =>
      _audiobookTranscribeImportQueueSlot.obtain(
        _ownerScope,
        () => AudiobookTranscribeImportQueue(
          store: File(
            AppStorageArea.audiobookTranscribeJobs.pathUnder(
              databaseDirectory.path,
            ),
          ),
          transcriber: AppAudiobookTranscriber(
            serviceFactory: createAsrTranscriptionService,
            preferredLanguageTag: () => prefsRepo.asrTranscribeLanguage,
          ),
          importer:
              (
                AudiobookTranscribeJob job,
                String subtitlePath,
                AudiobookTranscribeImportSink sink,
              ) async {
                final String? key = await importTranscribedAudiobook(
                  db: database,
                  srtBookRepo: SrtBookRepository(database),
                  audiobookRepo: AudiobookRepository(database),
                  subtitlePath: subtitlePath,
                  audioPaths: job.audioPaths,
                  contentPath: job.contentPath,
                  targetBookKey: job.targetBookKey,
                  title: job.title,
                  onStep: sink.step,
                  onCoverage: sink.coverage,
                );
                if (job.serverOrigin case final MediaServerItemOrigin origin
                    when key != null) {
                  await discoveryHost.mediaServerBookRegistrar
                      .registerAudiobook(origin, key);
                }
                return key;
              },
        ),
      );

  /// 入库那一步写库：本代关闭时在跑的入库等它写完；在跑的转录在下一个检查点暂停，进度留在
  /// ASR 任务目录，任务回到排队、下次启动续跑。槽位随之清空：数据根可能迁移，下一代按新目录重建。
  late final OwnedSlot<AudiobookTranscribeImportQueue>
  _audiobookTranscribeImportQueueSlot =
      OwnedSlot<AudiobookTranscribeImportQueue>(
        'audiobookTranscribeImportQueue',
        (AudiobookTranscribeImportQueue queue) => queue.close(),
      );

  /// 有声书素材库（懒建）。目录由用户在设置里指定，扫描结果缓存在服务内；
  /// 改目录后调 [AudiobookMaterialService.refresh] 重扫。
  @override
  AudiobookMaterialService get audiobookMaterialService =>
      _audiobookMaterialService ??= AudiobookMaterialService(
        readDirs: () =>
            decodeAudiobookMaterialDirs(prefsRepo.audiobookMaterialDirs),
      );
  AudiobookMaterialService? _audiobookMaterialService;

  /// 字幕书的远端音频绑定 → 可播放的流式接缝；服务器配置已删 / 已登出 / 不认识的协议时
  /// 返回 null（调用方当作「没有可播放的音频」）。
  AudiobookRemotePlayback? remotePlaybackFor(RemoteAudioBinding binding) {
    if (binding.provider == RemoteAudioBinding.providerJellyfin) {
      final JellyfinAccountApis accounts = discoveryHost.jellyfinAccounts;
      return accounts.configOf(binding.serverConfigId) == null
          ? null
          : JellyfinRemotePlayback(
              api: () => accounts.apiOf(binding.serverConfigId),
              binding: binding,
            );
    }
    final AudiobookshelfApi? api = audiobookshelfApiForBinding(binding);
    return api == null
        ? null
        : AudiobookshelfRemotePlayback(
            api: api,
            binding: binding,
            deviceId: () => SyncRepository(database).getOrCreateDeviceId(),
            // 两路回调会并发落库：只写各自的列，不读出整行再覆盖。
            onPushed: (int nowMs) => RemoteAudioBindingRepository(
              database,
            ).updateProgressMarks(binding.srtBookUid, localProgressAt: nowMs),
            onSynced: (int serverProgressAt, int syncedAt) =>
                RemoteAudioBindingRepository(database).updateProgressMarks(
                  binding.srtBookUid,
                  serverProgressAt: serverProgressAt,
                  progressSyncedAt: syncedAt,
                ),
            onSyncError: (String what, Object error) => ErrorLogService.instance
                .log('AudiobookshelfProgress.$what', error, StackTrace.current),
          );
  }

  /// 远端绑定 → 那台 Audiobookshelf 服务器的共享协议层实例（借用，不得 close）；
  /// 服务器配置已删 / 已登出 / 不是 Audiobookshelf 时返回 null。
  AudiobookshelfApi? audiobookshelfApiForBinding(RemoteAudioBinding binding) {
    if (binding.provider != RemoteAudioBinding.providerAudiobookshelf) {
      return null;
    }
    for (final AudiobookshelfServerConfig server
        in prefsRepo.discoveryAudiobookshelfServers) {
      if (server.id == binding.serverConfigId) {
        return discoveryHost.audiobookshelfApis.apiFor(server);
      }
    }
    return null;
  }

  /// 起会话用的解析器：本机书照旧，绑在服务器上的字幕书走流式。
  AudiobookSessionLauncher newAudiobookSessionLauncher() =>
      AudiobookSessionLauncher(
        database,
        remoteResolver: remotePlaybackFor,
        beforeReadingState: mediaServerBookSync.refreshBeforePlayback,
      );

  /// 从 Jellyfin 来的书、漫画、有声书与服务器双向同步阅读 / 收听位置。随这一代数据库
  /// 建、随它关。
  @override
  MediaServerBookSyncService get mediaServerBookSync =>
      _mediaServerBookSyncSlot.obtain(
        _ownerScope,
        () => MediaServerBookSyncService(
          db: database,
          prefs: prefsRepo.core,
          jellyfin: JellyfinAccountApis(prefsRepo.core),
          isPlaying: (String progressKey) =>
              audiobookHost.audiobookSession.holdsAudiobook(progressKey),
          seekPlaying: (String progressKey, int positionMs) => audiobookHost
              .audiobookSession
              .followAudiobookPosition(progressKey, positionMs),
          // 启动时那一轮可能比首帧还早，那时浮条没有地方画。
          onNotice: (MediaServerBookSyncNotice notice) => unawaited(
            WidgetsBinding.instance.waitUntilFirstFrameRasterized.then(
              (_) => FushiToast.show(
                msg: mediaServerBookSyncNoticeText(notice),
                toastLength: Toast.LENGTH_LONG,
              ),
            ),
          ),
        )..start(),
      );
  late final OwnedSlot<MediaServerBookSyncService> _mediaServerBookSyncSlot =
      OwnedSlot<MediaServerBookSyncService>(
        'mediaServerBookSync',
        (MediaServerBookSyncService service) => service.close(),
      );

  // 注：远端视频播放偏好（调轴/音轨/副字幕源/副字幕调轴）不再走本层门面——统一
  // 落 `video_remote_*_` prefs 键对（播放偏好同步泛化批，键定义在
  // fushi_library_host_service.dart，页面直用 prefsRepo.getPref/setPref）。

  /// Show the dictionary menu. This should be callable from many parts of the
  /// app, so it is appropriately handled by the model.
  ///
  /// [initialAction]：页面一出现就跑的导入动作（查词主页空态的导入面方式块，IM23）。
  Future<void> showDictionaryMenu({
    List<String> initialImportPaths = const <String>[],
    DictionaryImportAction? initialAction,
  }) async {
    final ctx = _ctx;
    if (ctx == null) return;
    await Navigator.push(
      ctx,
      adaptivePageRoute(
        context: ctx,
        builder: (context) => DictionaryDialogPage(
          initialImportPaths: initialImportPaths,
          initialAction: initialAction,
        ),
      ),
    );

    notifyListeners();
    dictionaryMenuNotifier.notifyListeners();
  }

  /// 当前激活配置（Profile）的名字：词典管理页顶栏副标题「配置 · 名字」。读不到
  /// （还没有配置行）为 null。
  Future<String?> activeProfileName() async {
    final ProfileRepository repo = interconnectProfileRepository();
    final ProfileRow? row = await repo.getProfileById(
      await repo.getActiveProfileId(),
    );
    return row?.name;
  }

  /// Show the profiles management page.
  Future<void> showProfilesMenu() async {
    final ctx = _ctx;
    if (ctx == null) return;
    await Navigator.push(
      ctx,
      adaptivePageRoute(
        context: ctx,
        builder: (context) => const ProfileManagementPage(),
      ),
    );
    notifyListeners();
  }

  /// 汉字卡的折叠三态（拍板台 6uasoIUvSR，「汉字」分区里的折叠控件）：混合词典写它
  /// 汉字部分自己的键，纯 kanji 词典就是它自己的三态（它没有术语部分）。
  Future<void> setDictionaryKanjiCardCollapseState(
    Dictionary dictionary,
    DictionaryCollapseState state,
  ) => dictionary.hasEmbeddedKanji
      ? dictRepo.setDictionaryKanjiPartCollapseState(dictionary, state)
      : dictRepo.setDictionaryCollapseState(
          dictionary,
          JapaneseLanguage.instance.languageCode,
          state,
        );

  Future<void> toggleDictionaryHidden(Dictionary dictionary) async {
    await dictRepo.toggleDictionaryHidden(
      dictionary,
      JapaneseLanguage.instance.languageCode,
    );
    // toggleDictionaryHidden persists the dict, which fires _onCacheRebuild
    // (DictionaryLookupService.requestEngineReschedule) and reloads the engine WITHOUT the now-hidden
    // dictionary (any type, BUG-3454). But a popupJson cached while the dict was still
    // enabled would keep showing its values on the next (cache-hit) lookup, so
    // drop the search caches too — mirrors the delete paths (BUG-171/BUG-177).
    dictRepo.clearDictionaryResultsCache();
  }

  /// 服务器托管词典目录的刷新者（主进程初始化后才有；弹窗进程没有）。
  RemoteDictionaryCatalogService? get remoteDictionaryCatalog =>
      _remoteDictionaryCatalog;

  /// 目录服务绑的是这一代连接与词典仓库：本代关闭时停（配对列表订阅一起撤）。
  late final OwnedSlot<RemoteDictionaryCatalogService>
  _remoteDictionaryCatalogSlot = OwnedSlot<RemoteDictionaryCatalogService>(
    'remoteDictionaryCatalog',
    (RemoteDictionaryCatalogService catalog) {
      catalog.dispose();
      SyncRepository.fushiClientUrlsRevision.removeListener(
        _onPairedFushiClientUrlsChanged,
      );
    },
  );
  RemoteDictionaryCatalogService? get _remoteDictionaryCatalog =>
      _remoteDictionaryCatalogSlot.valueOrNull;
  AppLifecycleListener? _remoteDictionaryCatalogLifecycle;

  /// 建（或随数据库重建）服务器词典目录刷新者：跟随配对列表、回前台按 host 节流
  /// 刷新，启动时先补一次。
  void _startRemoteDictionaryCatalog() {
    final DatabaseSession session = _requireSession();
    // 同一代里重建：旧的先收（它的收尾同步摘掉配对列表订阅，下面再挂不会重复）。
    final RemoteDictionaryCatalogService catalog = _remoteDictionaryCatalogSlot
        .replace(session, () {
          // 「词典服务器」行的副本跟同一条配对列表广播。
          SyncRepository.fushiClientUrlsRevision.addListener(
            _onPairedFushiClientUrlsChanged,
          );
          unawaited(refreshPairedFushiClientUrls());
          final SyncRepository syncRepository = SyncRepository(
            session.database,
          );
          return RemoteDictionaryCatalogService(
            syncRepository: syncRepository,
            transport: InterconnectHostFanout(repo: syncRepository),
            dictionaries: dictRepo,
            reachability: dictionaryLookup.remoteDictionaryReachability,
          )..start();
        });
    _remoteDictionaryCatalogLifecycle ??= AppLifecycleListener(
      onResume: () {
        final RemoteDictionaryCatalogService? current =
            _remoteDictionaryCatalog;
        if (current != null) _refreshRemoteDictionaryCatalog(current);
      },
    );
    _refreshRemoteDictionaryCatalog(catalog);
  }

  /// 后台刷新（失败已由服务记进错误日志，这里不让它冒成未处理异常）。
  static void _refreshRemoteDictionaryCatalog(
    RemoteDictionaryCatalogService catalog,
  ) => unawaited(
    catalog.refreshOnResume().then<void>((_) {}, onError: (Object _) {}),
  );

  /// Requests for full external storage permissions. Required to handle video
  /// files and their subtitle files in the same directory.
  ///
  /// **只申请存储权限，不碰相机**（BUG-1209）。本函数的全部调用点都是「选扫描根 /
  /// 选文件 / 改下载目录」（`media/import/real_path_directory_picker.dart`），它们只需要
  /// 读盘。此前这里顺带 `requestCameraPermission()`：用户理解不了选个文件夹为什么要给
  /// 相机，合理反应是拒绝，而在同一串权限流程里拒绝很可能把本该给的存储权限一起否掉
  /// ——于是「加了扫描根却扫不出东西」。
  ///
  /// 相机是另一件事，归真正需要相机的入口自己申请：当前唯一的相机消费方
  /// `creator/enhancements/camera_enhancement.dart` 走 image_picker 的 `ImageSource.camera`
  /// 系统拍照 intent，而 `AndroidManifest.xml` 并未声明 `android.permission.CAMERA`，
  /// 该 intent 本就不需要运行时权限，故它从来没有、也不需要调这里。
  ///
  /// 早退门同样只看存储：旧版的 `&& hasCameraPermission()` 在安卓上恒为 false
  /// （CAMERA 未在 manifest 声明 → permission_handler 直接判 denied），使得存储已授权时
  /// 也永远走不进早退分支。
  @override
  Future<void> requestExternalStoragePermissions() async {
    if (await platformServices.permission.hasExternalStoragePermission()) {
      return;
    }
    if (prefsRepo.isFirstTimeSetup) {
      FushiToast.show(
        msg: t.storage_permissions,
        toastLength: Toast.LENGTH_SHORT,
        gravity: ToastGravity.BOTTOM,
        severity: ToastSeverity.info,
      );
    }

    await platformServices.permission.requestExternalStoragePermission();
  }

  /// 当前是否已有全文件访问权限（[ExternalStorageAccess]，真实路径选择器用）。
  @override
  Future<bool> hasExternalStoragePermission() =>
      platformServices.permission.hasExternalStoragePermission();

  // ── Anki integration (delegated to AnkiIntegration) ─────────────────

  static const MethodChannel methodChannel = FushiChannels.anki;

  Future<void> showAnkidroidApiMessage() =>
      ankiIntegration.showApiMessage(_ctx);

  Future<void> requestAnkidroidPermissions() =>
      ankiIntegration.requestPermissions();

  Future<List<String>> getDecks() => ankiIntegration.getDecks(_ctx);

  Future<List<String>> getModelList() => ankiIntegration.getModelList(_ctx);

  DictionaryFormat getDictionaryFormat(Dictionary dictionary) =>
      dictionaryFormats[dictionary.formatKey]!;

  Future<List<String>> getFieldList(String model) =>
      ankiIntegration.getFieldList(model, _ctx);

  // ── file export (delegated to FileExportManager) ───────────────────

  File getImageExportFile({bool fallback = false}) =>
      _fileExportManager.getImageExportFile(fallback: fallback);

  File getImageCompressedFile({bool fallback = false}) =>
      _fileExportManager.getImageCompressedFile(fallback: fallback);

  File getAudioExportFile({bool fallback = false, String ext = 'mp3'}) =>
      _fileExportManager.getAudioExportFile(fallback: fallback, ext: ext);

  File getPreviewImageFile(Directory directory, int index) =>
      _fileExportManager.getPreviewImageFile(directory, index);

  File getAudioPreviewFile(Directory directory, {String ext = 'mp3'}) =>
      _fileExportManager.getAudioPreviewFile(directory, ext: ext);

  File getThumbnailFile() => _fileExportManager.getThumbnailFile();

  /// Refresh all screens and have them respond to new variables.
  Future<void> refresh() async {
    notifyListeners();
  }

  /// Whether or not the media item should be killed upon exit.
  bool _shouldKillMediaOnPop = false;

  /// A helper function for launching a media source.
  Future<void> openMedia({
    required WidgetRef ref,
    required MediaSource mediaSource,
    bool killOnPop = false,
    bool pushReplacement = false,
    MediaItem? item,
    Bookmark? initialBookmarkJump,
    bool recordHistory = true,
    bool waitUntilClosed = true,
    Widget Function()? launchPageBuilder,
  }) async {
    // 已迁移只读态（Fushi 迁移 P1-4b）：单闸门挡掉全部媒体打开路径——进度/
    // 统计/制卡的所有写点都在媒体页内，媒体不开则写路径整体不可达（好过在
    // 每个写点各加一个特例分支）。老版此时只保留「重新导出」通道。
    if (database.writeGate.isReadonly) {
      showStorageReadonlyNotice();
      return;
    }
    if (killOnPop) {
      _shouldKillMediaOnPop = true;
    }

    mediaSource.clearCurrentSentence();
    mediaSource.clearExtraData();
    // TODO-perf（开媒体反馈）：audio_service 冷启是平台通道重活（冷路径可达数百
    // ms），此前串行挡在 Navigator.push 之前——点下卡片后到路由动画开始前屏幕零
    // 反馈的那段就在这里。改为起跑不阻塞导航：AudioController.initialiseHandler
    // 记忆化在飞 future（并发安全），真正需要 handler 的消费端（reader 的
    // _resolveAudioSlot、书架后台听书 startBackgroundListening）await 同一份，
    // 「会话挂通知前 handler 必就绪」的时序契约不变。方法自带兜底构造、永不抛，
    // unawaited 安全。
    unawaited(audioCtrl.initialiseHandler());

    _currentMediaSource = mediaSource;
    if (item != null) {
      _currentMediaItem = item;
    }
    // TODO-1375：把「媒体已打开」推给可靠通知源，让 macOS 根 sidebar 隐藏（阅读全宽）。
    mediaOpenNotifier.value = true;

    _overrideDictionaryColor = null;
    _overrideDictionaryTheme = null;

    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

    if (recordHistory && item != null && mediaSource.implementsHistory) {
      mediaHistoryRepo.addMediaItem(item);
    }

    final ctx = _ctx;
    if (ctx == null || !ctx.mounted) return;
    Widget buildPage(BuildContext context) =>
        launchPageBuilder?.call() ??
        mediaSource.buildLaunchPage(
          item: item,
          initialBookmarkJump: initialBookmarkJump,
        );
    final Route<dynamic> route = mediaSource.launchesWithMaterialTransition
        ? FushiMaterialTransitionPageRoute<dynamic>(builder: buildPage)
        : adaptivePageRoute<dynamic>(context: ctx, builder: buildPage);
    final Future<dynamic> routeDone = pushReplacement
        ? Navigator.pushReplacement(ctx, route)
        : Navigator.push(ctx, route);
    MediaSessionWakelock.holdUntilClosed(
      routeDone,
      enable: ReaderFushiSource.instance.keepScreenAwake,
    );
    if (waitUntilClosed) {
      await routeDone;
    } else {
      unawaited(routeDone);
    }
  }

  /// Ends a media session and ensures that values are reset.
  Future<void> closeMedia({
    required WidgetRef ref,
    required MediaSource mediaSource,
    MediaItem? item,
  }) async {
    audioCtrl.audioHandler?.mediaItem.add(null);

    mediaSource.setShouldGenerateImage(value: true);
    mediaSource.setShouldGenerateAudio(value: true);
    mediaSource.clearCurrentSentence();
    mediaSource.clearExtraData();
    _currentMediaSource = null;
    _currentMediaItem = null;
    // TODO-1375：把「媒体已关闭」推给可靠通知源，保证退出阅读器后 macOS 根 sidebar
    // 必然重建恢复（不再依赖碰巧有别的 notifyListeners 触发 builder 重跑）。
    mediaOpenNotifier.value = false;
    _overrideDictionaryColor = null;
    _overrideDictionaryTheme = null;
    // Returning to the home/menu shell: restore both system bars.
    await setHomeShellSystemUiMode();
    // TODO-1275 / BUG-361 / BUOxDR9WIJ: returning to the home shell — verify
    // desktop_drop's Windows OS drop registration and re-register only if it
    // is really gone (logged as a diagnostic). Page routes are also covered by
    // DesktopDropRouteObserver; this keeps the non-route media close path.
    await DesktopDropReinitializer.verifyAndRepair('closeMedia');
    await mediaSource.onSourceExit(appModel: this, ref: ref);

    await audioCtrl.audioHandler?.stop();

    mediaSource.mediaType.refreshTab();
    DictionaryMediaType.instance.refreshTab();

    if (_shouldKillMediaOnPop && await UserExitGate.confirmExit()) {
      shutdown();
    }
  }

  /// A helper function for opening the creator from any page in the
  /// application for editing purposes.
  Future<void> openStash({
    required Function(String) onSelect,
    required Function(String) onSearch,
  }) async {
    final ctx = _ctx;
    if (ctx == null) return;
    await showAppDialog(
      context: ctx,
      builder: (context) =>
          OpenStashDialogPage(onSelect: onSelect, onSearch: onSearch),
    );
  }

  /// A helper function for opening a text segmentation dialog.
  Future<void> openTextSegmentationDialog({
    required String sourceText,
    List<String>? segmentedText,
    Function(FushiTextSelection)? onSelect,
    Function(FushiTextSelection)? onSearch,
  }) async {
    if (sourceText.trim().isEmpty) {
      return;
    }

    segmentedText ??= await JapaneseLanguage.instance.textToWords(sourceText);
    final ctx = _ctx;
    if (ctx == null || !ctx.mounted) return;
    await showAppDialog(
      context: ctx,
      builder: (context) => TextSegmentationDialogPage(
        sourceText: sourceText,
        segmentedText: segmentedText!,
        onSelect: onSelect,
        onSearch: onSearch,
      ),
    );
  }

  /// A helper function for opening an example sentence dialog.
  Future<void> openExampleSentenceDialog({
    required List<String> exampleSentences,
    required Function(List<String>) onSelect,
    Function(List<String>)? onAppend,
  }) async {
    final ctx = _ctx;
    if (ctx == null) return;
    await showAppDialog(
      context: ctx,
      builder: (context) => ExampleSentencesDialogPage(
        exampleSentences: exampleSentences,
        onSelect: onSelect,
        onAppend: onAppend,
      ),
    );
  }

  // ── search history & stash (delegated to MediaHistoryRepository) ────

  void addToStash({required List<String> terms}) {
    if (terms.isEmpty) return;
    if (!terms.any((t) => t.trim().isNotEmpty)) return;

    mediaHistoryRepo.addToStashData(terms: terms);

    if (terms.length == 1) {
      FushiToast.show(
        msg: t.stash_added_single(term: terms.first),
        toastLength: Toast.LENGTH_SHORT,
        gravity: ToastGravity.BOTTOM,
        severity: ToastSeverity.success,
      );
    } else {
      FushiToast.show(
        msg: t.stash_added_multiple,
        toastLength: Toast.LENGTH_SHORT,
        gravity: ToastGravity.BOTTOM,
        severity: ToastSeverity.success,
      );
    }
  }

  Future<void> removeFromStash({required String term}) async {
    await mediaHistoryRepo.removeFromStashData(term: term);
    FushiToast.show(
      msg: t.stash_clear_single(term: term),
      toastLength: Toast.LENGTH_SHORT,
      gravity: ToastGravity.BOTTOM,
      severity: ToastSeverity.success,
    );
  }

  /// Shown when a query fails to be made to an online service. For example,
  /// when there is no internet connection.
  void showFailedToCommunicateMessage() {
    FushiToast.show(
      msg: t.failed_online_service,
      toastLength: Toast.LENGTH_SHORT,
      gravity: ToastGravity.BOTTOM,
      severity: ToastSeverity.error,
    );
  }

  /// 从查词历史里移除一条（首页查词左栏行尾「⋯」菜单）。
  void removeFromDictionaryHistory({required String searchTerm}) {
    dictRepo.removeHistoryResult(searchTerm);
    dictionaryEntriesNotifier.notifyListeners();
  }

  @override
  Future<void> clearDictionaryHistory() async {
    await dictRepo.clearDictionaryHistory();
    dictionaryEntriesNotifier.notifyListeners();
  }

  // ── media item CRUD (delegated to MediaHistoryRepository) ───────────

  Future<void> deleteMediaItem(MediaItem item) async {
    MediaSource mediaSource = item.getMediaSource(appModel: this);
    await mediaSource.clearOverrideValues(
      thumbnailsDirectory: thumbnailsDirectory,
      item: item,
    );
    await mediaSource.onMediaItemClear(item);
    await mediaHistoryRepo.deleteMediaItemById(item);
  }

  /// Copies a [term] to clipboard and shows an appropriate toast.
  void copyToClipboard(String term) {
    platformServices.clipboard.copyToClipboard(term);

    /// Redundant to do this with the share notification on Android 33+
    if (platformServices.clipboard.shouldShowCopyToast) {
      FushiToast.show(
        msg: t.copied_to_clipboard,
        toastLength: Toast.LENGTH_SHORT,
        gravity: ToastGravity.BOTTOM,
        severity: ToastSeverity.success,
      );
    }
  }

  /// For a given [MediaType], return the selected media source. If there is
  /// no persisted media source, use the first source in the list.
  MediaSource getCurrentSourceForMediaType({required MediaType mediaType}) {
    MediaSource fallbackSource = mediaSources[mediaType]!.values.first;
    final String? uniqueKey = prefsRepo.currentSourceKeyFor(
      mediaType.uniqueKey,
    );
    return mediaSources[mediaType]![uniqueKey] ?? fallbackSource;
  }

  // ── player preferences (delegated to PreferencesRepository) ─────────

  /// 书架文件夹导入 / 本地书籍来源扫描的转录端口：书配上了有声书音频但没有字幕时，
  /// 把音频排进转录队列、转完对齐到这本书。本机没有 ASR、总开关或子开关任一关着时
  /// 为 null（[folderImportTranscribeEnabled]；扫描器把这类书计入「缺字幕」）。
  /// 来源级条件（本地、非 iOS 书签）由扫描器按来源判断
  /// （[folderImportSourceCanTranscribe]）。
  BookAudiobookTranscribePort? get folderImportTranscribePort {
    if (!folderImportTranscribeEnabled(
      asrSupported: isAsrSupported,
      autoTranscribe: prefsRepo.audiobookAutoTranscribe,
      folderImportTranscribe: prefsRepo.audiobookFolderImportTranscribe,
    )) {
      return null;
    }
    return ({
      required String bookKey,
      required List<String> audioPaths,
      required String title,
    }) => enqueueFolderImportTranscription(
      queue: audiobookTranscribeImportQueue,
      bookKey: bookKey,
      audioPaths: audioPaths,
      title: title,
    );
  }

  // ── player streams & audio handler (delegated to AudioController) ───

  // ── 作品级配置会话（反馈 kEFPY4cuKZ） ─────────────────────────────────

  /// 主进程：最近一次发布的作品会话（[kWorkProfileSessionPrefKey] 的值）。
  String? _publishedWorkSession;

  /// 主进程：发布串行化（两次发布的写入不能乱序落库）。
  Future<void> _workSessionPublish = Future<void>.value();

  /// 主进程把当前生效的作品会话（配置 id + 会话内写入次数）写进共享偏好表，`:popup` 进程 /
  /// 悬浮词典下一次查词时经 `prefs_version` 看到并镜像。值没变就不写。
  void _publishWorkProfileSession() {
    final String value = WorkProfileScope.instance.publishedSessionValue;
    if (value == _publishedWorkSession) return;
    _publishedWorkSession = value;
    _workSessionPublish = _workSessionPublish
        .then((_) => prefsRepo.setWorkProfileSession(value))
        .catchError((Object e, StackTrace stack) {
          ErrorLogService.instance.log('publishWorkProfileSession', e, stack);
        });
  }

  /// 主进程最近一次发布的作品会话已落库时（测试 / 诊断用）。
  @visibleForTesting
  Future<void> get workProfileSessionPublished => _workSessionPublish;

  /// 弹窗进程镜像主进程作品会话用的持有者。
  final Object _mainProcessWorkSessionOwner = Object();

  /// 弹窗进程：已镜像的发布值（null = 还没镜像过）。
  String? _mirroredWorkSession;

  /// 弹窗进程：按主进程发布的作品会话（[kWorkProfileSessionPrefKey]，读自刚重载的偏好缓存）
  /// 装上 / 换掉 / 撤下本 isolate 的作品会话覆盖层——与主进程同一条 [WorkProfileScope.enterCombos]，
  /// 不另写一份作品配置逻辑。返回时按新会话重读的缓存已就绪。
  Future<void> mirrorMainProcessWorkSession() async {
    final String published = prefsRepo.workProfileSession;
    if (published == _mirroredWorkSession) return;
    _mirroredWorkSession = published;
    await WorkProfileScope.instance.mirrorPublishedSession(
      owner: _mainProcessWorkSessionOwner,
      published: published,
      repository: ProfileRepository(
        _database,
        platformServices.createAnkiRepository(),
        normalizesCombos: !isAuxiliaryProcess,
      ),
    );
    await prefsRepo.core.settled;
  }

  // ── search & dictionary display (delegated to PreferencesRepository) ─

  /// 游戏内查词卡的「有效最大宽高」（跟随 app 内 / 解锁后独立）。
  /// 与 [overlayLookupEffectiveSize] 分开：卡片贴在游戏客户区里，合适尺寸与浮在整块
  /// 桌面上的覆盖窗本就不同，共用一个值必然一大一小。
  LookupSize get galCardLookupEffectiveSize => effectiveLookupSize(
    independent: prefsRepo.galCardLookupIndependentSize,
    sceneWidth: prefsRepo.galCardLookupMaxWidth,
    sceneHeight: prefsRepo.galCardLookupMaxHeight,
    sharedWidth: prefsRepo.popupMaxWidth,
    sharedHeight: prefsRepo.popupMaxHeight,
  );

  /// app 外覆盖查词卡的「有效最大宽高」（跟随 app 内 / 解锁后独立）。
  /// controller 的窗口尺寸测算读它，而不是直接读 [popupMaxWidth]/[popupMaxHeight]。
  LookupSize get overlayLookupEffectiveSize => effectiveLookupSize(
    independent: prefsRepo.overlayLookupIndependentSize,
    sceneWidth: prefsRepo.overlayLookupMaxWidth,
    sceneHeight: prefsRepo.overlayLookupMaxHeight,
    sharedWidth: prefsRepo.popupMaxWidth,
    sharedHeight: prefsRepo.popupMaxHeight,
  );

  /// 查词弹窗宿主实际是否走底部停靠：宿主所属模块自己的开关。[module] 为 `null`
  /// （查词页 / 外部弹窗 / 悬浮歌词等不属于四个媒体模块的宿主）时听
  /// [popupBottomDocked]。弹窗宿主一律经它判定，不再直读 [popupBottomDocked]。
  bool popupBottomDockedFor(ModuleId? module) => module == null
      ? prefsRepo.popupBottomDocked
      : prefsRepo.popupBottomDockedIn(module);

  @override
  Future<void> setModuleEnabled(ModuleId module, bool value) async {
    await prefsRepo.setModuleEnabled(module, value);
    // SRS 的「今天」与统计页共用日界 stats_day_reset_hour（设计铁律 G）。SRS 默认凌晨 4 点（与 Anki 一致），
    // 但它是默认关闭的模块：只在用户第一次打开 SRS、且从没自己设过日界时把它设为 4，
    // 不改动没开 SRS 的用户的统计口径（历史段不重分桶，只影响之后写入）。
    if (module == ModuleId.srs &&
        value &&
        prefsRepo.getPref(kStatDayResetHourPrefKey) == null) {
      await prefsRepo.setStatDayResetHour(SrsDayContext.defaultRolloverHour);
    }
    // 设置 schema 树按 locale 记忆化，两张投影表（阅读器/视频快捷面板）也惰性缓存。
    // 模块可见性会改变这些树的过滤结果，故翻转开关必须丢弃快照，否则快捷面板会
    // 继续发已被关掉模块的设置项（settings_schema.dart 的 `_SettingsSchemaCache`）。
    resetSettingsSchemaCache();
    if (module == ModuleId.sync) _applySyncModuleGate();
    // 打开「浏览」= 打开下载中心：与启动走同一入口补起服务（反馈 cliIUL82nf）。
    // 关掉时沿用既有规则——不在会话中途停服务（已推给引擎的种子照常下完），只是
    // 下次启动不再拉起。
    if (module == ModuleId.browse && value) {
      unawaited(downloadCenter.ensureDownloadCenterRunning());
    }
    // Media tracking back on: the first sync catches up what happened while it
    // was off (reconcile watermarks did not move); the screens re-read status.
    if (module == ModuleId.tracking) {
      _mediaTrackingService?.notifyStatusChanged();
      if (value) unawaited(mediaTrackingService.syncNow());
    }
    notifyListeners();
  }

  /// 「同步与备份 + 互联」模块会话中途翻转：同步层的门（[syncModuleGate]）跟着开合。
  ///
  /// 关：在飞的每一轮同步在下一个安全检查点中止（不打断正在落地的那一项，见
  /// `sync_module_gate.dart`），首页定时 sweep、退出书 / 切后台单本同步从下一次触发
  /// 起被门挡下；合集防抖观察者连同未决的防抖定时器一起撤掉。
  /// 开：门重新放行，首页定时 sweep 在下一个 tick 恢复；合集观察者重新装上（初始化
  /// 时模块关着就从没装过）。
  ///
  /// 互联 host 服务器不在此列：它是让别的设备连本机的常驻服务，启停有端口与发现
  /// 广播的副作用，仍按「下次启动不再拉起」处理。
  void _applySyncModuleGate() {
    final bool open = moduleVisibility.isEnabled(ModuleId.sync);
    syncModuleGate.setOpen(open);
    if (!open) {
      uninstallCollectionsSyncWatcher();
    } else if (isDatabaseReady) {
      installCollectionsSyncWatcher(db: database);
    }
  }

  Future<void> setModuleOrder(
    List<ModuleId> order, {
    required int? settingsSlot,
  }) async {
    await prefsRepo.setModuleOrder(order, settingsSlot: settingsSlot);
    notifyListeners();
  }

  /// 「此刻哪些模块可见」——pref 真值与平台判据的**唯一合成**。
  ///
  /// 全 app 的门控一律读它。此前底栏与 macOS 侧栏各手抄一份七参表，`games` 的
  /// `Platform.isWindows` 判据抄了两遍、漏了一遍（macOS 那份靠缺省值蒙对）。
  ///
  /// 平台判据取自 [PlatformServices]（那是本类「不必知道自己跑在哪个平台」的出口），
  /// 不再直读 `dart:io` —— 直读会让 widget 测试无缝可注，Windows 独有的模块
  /// （galgame）在 Linux CI 上被静默滤掉而本机全绿。
  @override
  ModuleVisibility get moduleVisibility => ModuleVisibility.resolve(
    prefOf: prefsRepo.moduleEnabled,
    order: prefsRepo.moduleOrder,
    settingsSlot: prefsRepo.moduleSettingsSlot,
    isWindows: platformServices.isWindows,
    isDesktop: platformServices.isDesktop,
    isIOS: platformServices.isIOS,
    isAndroid: platformServices.isAndroid,
  );

  /// Media tracking is on ([isMediaTrackingEnabled], the one answer). The
  /// tracking service reads it through its `trackingOn` switch.
  bool get isMediaTrackingOn => isMediaTrackingEnabled(moduleVisibility);

  /// games 模块在本平台上的形态（本机 galgame 库 / 串流接收端）。平台判据同样
  /// 取自 [PlatformServices]，理由同上。
  GamesModuleForm get gamesModuleForm =>
      GamesModuleForm.on(isWindows: platformServices.isWindows);

  /// games 模块是否要挂外部 texthooker 台词页（非 Windows 桌面）。
  bool get gamesOffersExternalTexthooker => gamesModuleForm
      .offersExternalTexthooker(isDesktop: platformServices.isDesktop);

  @override
  int get maximumTerms => prefsRepo.maximumTerms;
  void addToDictionaryHistory({required DictionarySearchResult result}) {
    MediaType mediaType = mediaTypes.values
        .toList()[prefsRepo.currentHomeTabIndex];
    if (mediaType != DictionaryMediaType.instance) {
      ScrollController scrollController =
          DictionaryMediaType.instance.scrollController;
      if (scrollController.hasClients) {
        scrollController.jumpTo(0);
      }
    }

    dictRepo.addHistoryResult(result, prefsRepo.maximumDictionaryHistoryItems);
  }

  /// Check if the database is still open.
  @loadState
  bool get isDatabaseOpen => _isInitialised;

  /// Direct access to the Drift database instance.
  @override
  FushiDatabase get database => _database;

  /// Close the database without exiting the app (callers restart afterwards).
  ///
  /// 关的是当前这一代 [DatabaseSession]：先发关库信号、撤表订阅，取消本库名下的后台工作，
  /// 再按登记逆序收尾每个绑库资源（BUG-1505：下载 / 订阅 / 漫画队列等后台写手在关连接
  /// **之前**停下，否则关库后每次唤醒都撞「connection was closed」，合并导入时还是第二个写手；
  /// BUG-5387：旧库里读到的行身份不会写进备份恢复 / 迁移换上来的新库），最后关连接。
  ///
  /// [pipelineDrainTimeout] 只在**退出路径**给：见 [VideoDownloadPipelineService.stop] 的
  /// 注释——迁移导入 / 备份导入 / 数据根迁移也走这条链，它们在关库后要在文件层动整个 DB
  /// 目录，必须等到真收尾。
  Future<void> closeDatabase({Duration? pipelineDrainTimeout}) =>
      _closeDatabaseSession(drainTimeout: pipelineDrainTimeout);

  /// 关库前要等的后台写手（不归 AppModel 构造的子系统，如 SRS 同步调度器）。
  ///
  /// 每条关库路径都先把 [isInitialised] 置 false 再逐个等（这一步写在每一代的关库信号里，
  /// 见 [_beginDatabaseSession]，不在各路径里手写）：登记方据此不开新一轮，等在跑的一轮
  /// 收尾，连接才关。否则半截同步打在已关闭的连接上（反馈 OMWOurRQKb 日志
  /// `SrsDbStore._loadLocal`「connection was closed」）。
  final List<Future<void> Function()> _databaseCloseQuiescers =
      <Future<void> Function()>[];

  /// 登记一个关库前要等的写手（幂等按身份）。
  @override
  void addDatabaseCloseQuiescer(Future<void> Function() quiesce) {
    if (!_databaseCloseQuiescers.contains(quiesce)) {
      _databaseCloseQuiescers.add(quiesce);
    }
  }

  /// 撤销 [addDatabaseCloseQuiescer] 的登记。
  void removeDatabaseCloseQuiescer(Future<void> Function() quiesce) {
    _databaseCloseQuiescers.remove(quiesce);
  }

  /// Safely shutdown and stop database operations.
  Future<void> shutdown() async {
    await closeDatabase();
    await platformServices.lifecycle.exitApp();
  }

  Future<void> closeForPopup() async {
    await _closeDatabaseSession();
    // 词典引擎是进程级的（不绑这一代连接）：弹窗进程随后结束，这里一并释放。
    await FushiDicts.disposeInstance();
  }

  @override
  void dispose() {
    // 当前这一代的绑库资源（仓库、观察者、后台写手、单例 attach）统一由 session 逆序收尾；
    // dispose 是同步的，只能投递出去。这里不是关连接（与改造前一致）：连接、它名下的后台
    // 工作、与它同寿命的 SRS 存储都留给持有方——生产退出链此前已经 closeDatabase 整代关完
    // （这里就是空操作），测试 seam 接的连接归测试。下面只剩进程级的常驻服务。
    unawaited(_session?.detach());
    unawaited(_processLifetime.close());
    // BUG-913：对称释放 initialise() 起的 4 个 app-wide 常驻子系统。dispose 是同步的、
    // 这些 stop 多为 Future → fire-and-forget（unawaited）；先停常驻服务，再走现有
    // notifier/repo dispose，最后 super.dispose()。
    // 互联域：只收建过的服务端控制器 / 手机遥控宿主（没建过的不为销毁而构造）。
    syncHost.dispose();
    // 其余三个 stop 都 null 安全 / 单例安全，未启动也可调，无需 _isInitialised 守卫。
    unawaited(TexthookerWsClientManager.instance.stop());
    unawaited(browserExtensionHost.stopFushiApiServer());
    musicHost.dispose();
    _trackingPlugins?.changes.removeListener(_applyTrackingProviders);
    unawaited(_trackingPlugins?.dispose());
    _trackingPlugins = null;
    onlineSourcesHost.dispose();
    if (_themeListenerAdded) {
      // [_themeListenerAdded] = themeNotifier 已赋值。订阅由 session 撤（removeListener 允许在 dispose 之后调用）；notifier 对象到此为止。
      themeNotifier.dispose();
    }
    appUpdates.dispose();
    dictionaryMaintenance.dispose();
    recommendedPackDownloadController.dispose();
    dictionaryEntriesNotifier.dispose();
    dictionarySearchAgainNotifier.dispose();
    dictionaryMenuNotifier.dispose();
    incognitoNotifier.dispose();
    databaseCloseNotifier.dispose();
    homeDictionaryTabRequest.dispose();
    mediaOpenNotifier.dispose();
    // session 的控制流订阅引用 audioCtrl 的 stream，须在 audioCtrl.dispose 前拆。
    audiobookHost.dispose();
    audioCtrl.dispose();
    gamepadService.dispose();
    // Dispose the extracted repository notifiers (all ChangeNotifiers). Only
    // when fully initialised — a failed/partial init leaves these `late`
    // fields unassigned, and reading them would throw.
    _prefsRepo?.dispose();
    if (_isInitialised) {
      mediaHistoryRepo.dispose();
    }
    // 弹窗进程挂的后台再探测随实例停掉。
    dictionaryLookup.dispose();
    _remoteDictionaryCatalogLifecycle?.dispose();
    _remoteDictionaryCatalogLifecycle = null;
    // 下载中心：停网络监视、撤退出 flush、投递内置引擎宿主的关闭（存 resume）、收掉查字幕
    // 按需建的 registry（见 [DownloadCenter.dispose]）。
    downloadCenter.dispose();
    super.dispose();
  }

  Future<void> moveToBack() async {
    try {
      await platformServices.lifecycle.moveTaskToBack();
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.moveToBack', e, stack);
      debugPrint('[Fushi] moveToBack failed: $e');
    }
  }

  // ── tags, card export, CSS (delegated) ──────────────────────────────

  /// 不叠本机作品会话的挖词目标（激活配置的值）：替别的设备 / 浏览器扩展 / 游戏串流接收端
  /// 制卡（`hostMiningAnkiRepositoryProvider`）用——主机此刻打开着哪本书与对端无关。
  SrsMiningTarget get hostSrsMiningTarget {
    final PreferencesRepository prefs = prefsRepo;
    return prefs.withoutWorkScope(() => prefs.srsMiningTarget);
  }

  /// 本机制卡此刻落到哪里（[resolveMiningDestination] 的唯一 app 侧装配：模块开关 + 叠作品
  /// 会话的挖词目标 + 「制卡到已配对设备」）。装饰链、设置显隐、小组件、首页目标、弹窗标记
  /// 都只读它（经 `miningDestinationProvider`），不再各自拼 `srsMiningTarget == srs`。
  @override
  MiningDestination get miningDestination => resolveMiningDestination(
    localMiningInputs(
      srsModuleEnabled: moduleVisibility.isEnabled(ModuleId.srs),
      target: prefsRepo.srsMiningTarget,
      modules: moduleVisibility,
      prefs: prefsRepo,
    ),
  );

  /// 替别的设备 / 浏览器扩展 / 游戏串流接收端制卡时的落点：挖词目标读激活配置的值（不叠本机
  /// 作品会话），主机自己就是落卡端、不再转发。
  @override
  MiningDestination get hostMiningDestination => resolveMiningDestination(
    MiningInputs.landingHere(
      srsModuleEnabled: moduleVisibility.isEnabled(ModuleId.srs),
      target: hostSrsMiningTarget,
    ),
  );

  /// 按 [view] 那份配置替浏览器扩展制卡时的落点（挖词目标读 [view]，模块开关是整台设备的）。
  @override
  MiningDestination hostMiningDestinationForView(ProfileSettingsView view) =>
      resolveMiningDestination(
        MiningInputs.landingHere(
          srsModuleEnabled: moduleVisibility.isEnabled(ModuleId.srs),
          target: view.prefs.srsMiningTarget,
        ),
      );

  // 挖词目标 = Fushi 复习时的落地位置（牌组 / 笔记类型 / 非内置类型的字段映射）。
  SrsMiningDestination get srsMiningDestination =>
      srsMiningDestinationIn(prefsRepo);

  /// 不叠本机作品会话的复习制卡落点（激活配置的值），与 [hostSrsMiningTarget] 同一用途。
  @override
  SrsMiningDestination get hostSrsMiningDestination {
    final PreferencesRepository prefs = prefsRepo;
    return prefs.withoutWorkScope(() => srsMiningDestinationIn(prefs));
  }

  /// 写一个非 Lapis 笔记类型某字段的映射（[template] 为空串 = 明确不填）。
  Future<void> setSrsMiningFieldMapping(
    String noteTypeId,
    String fieldId,
    String template,
  ) {
    final Map<String, Map<String, String>> all = <String, Map<String, String>>{
      for (final MapEntry<String, Map<String, String>> e
          in prefsRepo.srsMiningFieldMappings.entries)
        e.key: Map<String, String>.of(e.value),
    };
    (all[noteTypeId] ??= <String, String>{})[fieldId] = template;
    return prefsRepo.setSrsMiningFieldMappings(all);
  }

  /// 全局 gal 制卡设置（设置页那一组）。
  GalMiningSettings get galMiningGlobalSettings => GalMiningSettings(
    imageMode: prefsRepo.galMiningImageMode,
    animatedFormat: prefsRepo.galMiningAnimatedFormat,
    stillFormat: prefsRepo.galMiningStillFormat,
    clipFormat: prefsRepo.galMiningClipFormat,
    audioLimit: GalMiningAudioLimit(
      mode: prefsRepo.galMiningAudioMode,
      seconds: prefsRepo.galMiningAudioSeconds,
    ),
  );

  /// 一次 gal 制卡实际生效的设置：全局 + [gameId]（`galgames.id`）的覆盖层。
  /// gameId 为空（不在库里的游戏 / 纯 WebSocket 文本源）时就是全局设置。
  ///
  /// 所有 gal 制卡入口都必须从这里取，传当前会话的
  /// `GalHookSessionController.activityGameKey`——各自读全局偏好会让「本游戏设置」
  /// 在漏改的入口上静默失效。
  @override
  GalMiningSettings galMiningSettingsForGame(String? gameId) {
    final GalMiningSettings global = galMiningGlobalSettings;
    if (gameId == null || gameId.isEmpty) return global;
    return GalMiningSettings.resolve(
      global: global,
      overrides: prefsRepo.galMiningOverrides(gameId),
    );
  }

  /// 复习目标为什么在首页上不出现（判据是 [miningDestination] 的
  /// [MiningDestination.reviewsInFushi]：复习模块开着、复习在 Fushi 复习里时才有复习数）。
  @override
  StudyGoalReviewsHidden? get studyGoalReviewsHidden =>
      studyGoalReviewsHiddenFor(
        srsModuleEnabled: moduleVisibility.isEnabled(ModuleId.srs),
        destination: miningDestination,
      );

  /// 用户在设置里改日界：本机统计日界 + 当前配置复习的翻日时刻（profile 字段，随同步 v2 传到别的设备，
  /// 多设备的「今天」一致，见 `SrsDbStore.dayContext`）。
  ///
  /// 只有用户的显式修改走这里；首次开复习时补的默认 4 点（[setStatDayResetHour]）只改本机偏好、不写复习，
  /// 免得每台设备各自写一条默认值、互相覆盖。此刻写不进复习（模块关着 / 未注入 / 打开失败）时给这份配置记一条
  /// 待写标记，下次它的复习库激活时补写（[flushPendingDayRollover]）——否则之后同步拉入的旧值会把这次修改改回去。
  ///
  /// 与 [flushPendingDayRollover] / [adoptSyncedDayRollover] 串行（[_serialDayRollover]）。
  Future<void> setStatDayResetHourByUser(int value) =>
      _serialDayRollover(() => _setStatDayResetHourByUser(value));

  Future<void> _setStatDayResetHourByUser(int value) async {
    await prefsRepo.setStatDayResetHour(value);
    final int hour = prefsRepo.statDayResetHour;
    // 日界写进激活配置解析出的那份复习库（组合阶段 4：默认共享库）。
    final String uid = await resolveSrsLibraryUid(database);
    if (uid.isEmpty) return;
    final SrsProfileStores Function()? reader = srsProfileStoresReader;
    SrsDbStore? store;
    try {
      store = reader == null
          ? null
          : await reader().storeFor(uid, fallbackRolloverHour: () => hour);
      if (store != null) {
        await _writeSrsDayRollover(store, hour);
        return;
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('setStatDayResetHourByUser', e, stack);
    }
    await prefsRepo.setPref(_srsDayRolloverPendingKey(uid), hour);
  }

  /// 复习库 [store] 激活时补写它那份配置的待写日界（[setStatDayResetHourByUser] 当时没写进去的显式修改）。
  /// 只补用户改过的值，没有标记什么都不做（默认值从不写进复习）。由 main.dart 挂到 `SrsProfileStores.onActivated`。
  Future<void> flushPendingDayRollover(SrsDbStore store) =>
      _serialDayRollover(() => _flushPendingDayRollover(store));

  Future<void> _flushPendingDayRollover(SrsDbStore store) async {
    final String key = _srsDayRolloverPendingKey(store.profileUid);
    final Object? pending = prefsRepo.getPref(key);
    if (pending is! int || pending < 0) return;
    try {
      await _writeSrsDayRollover(store, pending);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('flushPendingDayRollover', e, stack);
    }
  }

  /// 同步拉入之后：[profileUid] 复习里生效的翻日时刻 [synced] 是本机没见过的修改（别的设备的用户改了日界）时，
  /// 本机统计日界跟上，统计中心与复习用同一个「今天」（铁律 G）。
  ///
  /// 只认「新来的修改」：生效的修改记录与本机上次写下 / 采纳的是同一条（[_srsDayRolloverSeenKey]）就不动——
  /// 不拿 profile 里的旧值覆盖本机。这份配置还有待写的显式修改时也不动（它激活时补写、比旧值新）。单向：只改本机
  /// 偏好、不写回复习，不会来回同步。
  ///
  /// 生效值由 [readSynced] 在串行区里现读（通常是 `store.syncedDayRollover`），不接受区外先读好的值：用户正在改
  /// 日界时排在它后面，读到的就是用户刚写下的那条（已见）；区外先读会拿到用户改之前的修改记录、把本机统计日界
  /// 改回旧值，而复习字段是用户的新值，两边从此分叉。
  Future<void> adoptSyncedDayRollover(
    String profileUid,
    Future<SrsDayRollover?> Function() readSynced,
  ) =>
      _serialDayRollover(() => _adoptSyncedDayRollover(profileUid, readSynced));

  Future<void> _adoptSyncedDayRollover(
    String profileUid,
    Future<SrsDayRollover?> Function() readSynced,
  ) async {
    if (profileUid != await resolveSrsLibraryUid(database)) return;
    final Object? pending = prefsRepo.getPref(
      _srsDayRolloverPendingKey(profileUid),
    );
    if (pending is int && pending >= 0) return;
    final SrsDayRollover? synced = await readSynced();
    if (synced == null) return;
    final String seenKey = _srsDayRolloverSeenKey(profileUid);
    if (prefsRepo.getPref(seenKey) == synced.editId) return;
    await prefsRepo.setPref(seenKey, synced.editId);
    if (synced.hour != prefsRepo.statDayResetHour) {
      await prefsRepo.setStatDayResetHour(synced.hour);
    }
  }

  /// 把 [hour] 写成 [store] 那份配置复习的翻日时刻，记下生效的修改记录（之后的拉入不把它当新值），清待写标记。
  Future<void> _writeSrsDayRollover(SrsDbStore store, int hour) async {
    final SrsDayRollover? written = await store.setDayRolloverHour(hour);
    if (written != null) {
      await prefsRepo.setPref(
        _srsDayRolloverSeenKey(store.profileUid),
        written.editId,
      );
    }
    await prefsRepo.setPref(_srsDayRolloverPendingKey(store.profileUid), -1);
  }

  /// 日界的三个写入口（用户改值 / 激活时补写 / 拉入后采纳）都是「读本机状态 → 写复习或本机偏好 → 记已见 /
  /// 待写」的多步序列，交错会让本机统计日界与复习字段分叉（例如采纳读到旧修改后、在用户写完之后把偏好改回旧值）。
  /// 按调用顺序逐个跑；一个失败不挡后面的（错误照常交给它自己的调用方）。
  Future<void> _dayRolloverTail = Future<void>.value();

  Future<void> _serialDayRollover(Future<void> Function() body) {
    final Future<void> run = _dayRolloverTail.then((_) => body());
    _dayRolloverTail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  static String _srsDayRolloverPendingKey(String profileUid) =>
      '$kSrsDayRolloverPendingPrefKeyPrefix$profileUid';

  static String _srsDayRolloverSeenKey(String profileUid) =>
      '$kSrsDayRolloverSeenPrefKeyPrefix$profileUid';

  /// 配对列表的内存副本（主进程跟随 [SyncRepository.fushiClientUrlsRevision]），只给
  /// 设置页「查词 › 词典服务器」那行的同步副标题用（[remoteDictionaryServersSummary]）。
  /// 查词闸门不读它（弹窗进程没有这条广播），读 [remoteLookupEnabled]。
  HostIdentityBook<FushiClientUrl> get pairedFushiClientUrls =>
      _pairedFushiClientUrls;
  HostIdentityBook<FushiClientUrl> _pairedFushiClientUrls =
      HostIdentityBook<FushiClientUrl>(const <FushiClientUrl>[]);

  /// 重读 [pairedFushiClientUrls]。读失败只记日志、保留旧副本（只是一行副标题）。
  Future<void> refreshPairedFushiClientUrls() async {
    if (!isDatabaseReady) return;
    try {
      _pairedFushiClientUrls = await SyncRepository(
        _database,
      ).getHostIdentityBook();
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.pairedFushiClientUrls', e, stack);
    }
  }

  void _onPairedFushiClientUrlsChanged() =>
      unawaited(refreshPairedFushiClientUrls());

  /// galgame 游戏库仓储（v55 起真相源是 Drift 表 `galgames`，不再是偏好 JSON）。
  ///
  /// 懒建：绑的是 [database]，只有真正用到游戏库的路径才会碰它，冷启动不多跑查询。
  /// 库页/详情页直接用这个仓储做增删改与会话查询。
  ///
  /// 仓储绑的是这一代连接：本代关闭时丢掉，下一代懒建新的。
  @override
  GalgameRepository get galgameRepo =>
      _galgameRepoSlot.obtain(_ownerScope, _buildGalgameRepository);
  late final OwnedSlot<GalgameRepository> _galgameRepoSlot =
      OwnedSlot<GalgameRepository>('galgameRepo', (GalgameRepository _) {});

  GalgameRepository _buildGalgameRepository() => GalgameRepository(
    database,
    // 游玩状态改动上报媒体记录（Bangumi 收藏 type）。fail-open：同步不可用时
    // 本地状态照常生效，事件留在 outbox 由后续同步重试。
    onPlayStatusChanged: (String id, GalgamePlayStatus status) {
      if (!isMediaTrackingOn) return;
      unawaited(
        mediaTrackingService.recordGameStatus(gameId: id, status: status.value),
      );
    },
  );

  /// 当前缓存的游戏库列表（同步读，供 widget 首帧渲染）。首次进页面为空表，
  /// 页面在 initState 里调 [reloadGalgames] 从 DB 拉真值。
  List<GalgameEntry> get galgames => galgameRepo.games;

  /// 整表覆写游戏库（保持旧签名：调用方组装整列表后写入；缺失的 id 视为删除）。
  Future<void> setGalgames(List<GalgameEntry> games) =>
      galgameRepo.setGames(games);

  /// 从 DB 重载游戏库缓存。
  Future<List<GalgameEntry>> reloadGalgames() => galgameRepo.load();

  // ── 可视化样式规则 ───────────────────────────────────────────────────
  //
  // 上面两个 getter 是**用户手写的原文**，编辑器要拿它回填文本框，绝不能混进
  // 编译产物。下面的 effective* 才是注入弹窗的最终值（产物在前、手写在后）。

  /// 可视化样式规则表（真相源：偏好 [dictStyleRulesPrefKey]）。没装载就读抛：弹窗注入链
  /// （`buildPopupStaticSettingsJs`）只在初始化完成后的查词界面里跑。
  List<DictStyleRule> get dictStyleRules {
    // P2-E（2026-10-20）：按原文 memo。弹窗每次推结果都会读这里（effective* 两个
    // getter 各一次），此前每次都整串 JSON 解码一遍。键是偏好原文本身——写入点
    // [saveDictStyleRules]、备份恢复、Profile 切换改的都是同一个偏好值，原文一变
    // 自然换键，无需在任何写入点手动失效。
    final String raw = prefsRepo.dictStyleRulesRaw;
    final ({String raw, List<DictStyleRule> rules})? cached =
        _dictStyleRulesMemo;
    if (cached != null && cached.raw == raw) return cached.rules;
    final List<DictStyleRule> rules = List<DictStyleRule>.unmodifiable(
      decodeDictStyleRules(raw),
    );
    _dictStyleRulesMemo = (raw: raw, rules: rules);
    return rules;
  }

  ({String raw, List<DictStyleRule> rules})? _dictStyleRulesMemo;

  /// 保存规则表。CSS 一律在注入时由 `effective*DictCSS` 现算，不落编译产物缓存。
  Future<void> saveDictStyleRules(List<DictStyleRule> rules) async {
    await prefsRepo.setDictStyleRulesRaw(encodeDictStyleRules(rules));
    notifyListeners();
  }

  /// 注入弹窗的全局 CSS：可视化产物 + 用户手写。
  ///
  /// 手写那半走 [globalDictCSS] 而不是 `prefsRepo.globalDictCSS`：前者是可被子类
  /// 覆写的公开面，测试里的假 AppModel 正是靠覆写它来喂值的；直接穿透到
  /// prefsRepo 会把覆写全部绕过去（且在偏好未就绪时空指针）。
  String get effectiveGlobalDictCSS {
    final List<DictStyleRule> rules = dictStyleRules;
    final String authored = prefsRepo.globalDictCSS;
    // P2-E：规则表实例（上面按原文 memo，内容不变 ⇒ 同一实例）+ 手写原文都没变就
    // 不重编译。
    final ({List<DictStyleRule> rules, String authored, String css})? cached =
        _effectiveGlobalDictCssMemo;
    if (cached != null &&
        identical(cached.rules, rules) &&
        cached.authored == authored) {
      return cached.css;
    }
    final String css = mergeGeneratedAndAuthoredCss(
      buildGlobalDictStyleCss(rules),
      authored,
    );
    _effectiveGlobalDictCssMemo = (rules: rules, authored: authored, css: css);
    return css;
  }

  ({List<DictStyleRule> rules, String authored, String css})?
  _effectiveGlobalDictCssMemo;

  /// 注入弹窗的单典 CSS：可视化产物 + 用户手写，逐本合并。
  ///
  /// 键集是两边的并集——只设了可视化规则、没写过手写 CSS 的词典也必须出现在
  /// 结果里，否则规则静默失效。
  ///
  /// P2-E：规则表实例与手写表内容都没变时返回**同一个**不可变 Map 实例——弹窗注入侧
  /// 据实例身份跳过再次 jsonEncode（`buildPopupStaticSettingsJs`）。
  Map<String, String> get effectiveCustomDictCSS {
    final List<DictStyleRule> rules = dictStyleRules;
    // 同 [effectiveGlobalDictCSS]：走可覆写的公开 getter，别穿透 prefsRepo。
    final Map<String, String> authored = prefsRepo.customDictCSS;
    final ({
      List<DictStyleRule> rules,
      Map<String, String> authored,
      Map<String, String> css,
    })?
    cached = _effectiveCustomDictCssMemo;
    if (cached != null &&
        identical(cached.rules, rules) &&
        mapEquals(cached.authored, authored)) {
      return cached.css;
    }
    final Map<String, String> css = compileCustomDictCss(rules, authored);
    _effectiveCustomDictCssMemo = (
      rules: rules,
      authored: Map<String, String>.unmodifiable(authored),
      css: css,
    );
    return css;
  }

  ({
    List<DictStyleRule> rules,
    Map<String, String> authored,
    Map<String, String> css,
  })?
  _effectiveCustomDictCssMemo;

  // ── audio sources (delegated) ────────────────────────────────────────

  /// Anki 本地音频服务器（5050）内置预设 URL 的镜像，供 UI（重置默认）引用。
  static const String ankiLocalAudioUrl =
      PreferencesRepository.ankiLocalAudioUrl;

  @override
  List<AudioSourceConfig> get audioSourceConfigs =>
      audioSourceConfigsFrom(prefsRepo.audioSourceConfigs);

  /// 激活配置的全局音频源（不看打开着的作品）：同步收库、启动整理用。
  List<AudioSourceConfig> get _globalAudioSourceConfigs =>
      mergeAudioSourceConfigs(
        prefsRepo.withoutWorkScope(() => prefsRepo.audioSourceConfigs),
        localAudioManager.global.entries,
      );

  /// [audioSourceConfigs] 的合成本身：[saved] 是某份偏好里存的音频源配置（App 当前的，
  /// 或浏览器扩展所选配置的只读视图里的），本地音频库条目（本机已装的库，全局事实）按
  /// 路径合进去。
  @override
  List<AudioSourceConfig> audioSourceConfigsFrom(
    List<AudioSourceConfig> saved,
  ) => mergeAudioSourceConfigs(saved, localAudioManager.entries);

  List<AudioSourceConfig> get enabledAudioSourceConfigs => audioSourceConfigs
      .where((AudioSourceConfig source) => source.enabled)
      .toList(growable: false);

  @override
  List<String> get enabledAudioSources => enabledAudioSourcesFrom(
    enabledAudioSourceConfigs,
    prefsRepo.audioSources,
  );

  /// [enabledAudioSources] 的推导：[configs] 是已启用的音频源配置，[legacySources] 是
  /// 旧版纯 URL 列表（typed 配置为空时的回退）。
  @override
  List<String> enabledAudioSourcesFrom(
    List<AudioSourceConfig> configs,
    List<String> legacySources,
  ) {
    if (configs.isNotEmpty) {
      return configs
          .map((AudioSourceConfig source) {
            switch (source.kind) {
              case AudioSourceKind.fushiRemote:
                return WordAudioSourceResolver.fushiRemoteAudioUrl;
              case AudioSourceKind.localAudio:
                return WordAudioSourceResolver.localAudioUrl;
              case AudioSourceKind.remoteAudio:
                return source.url ?? '';
            }
          })
          .where((String source) => source.isNotEmpty)
          .toList(growable: false);
    }
    final List<String> sources = legacySources
        .where((source) => source != WordAudioSourceResolver.localAudioUrl)
        .toList(growable: false);
    // 删了 master 总开关后，本地音频是否参与 legacy 回退路径，
    // 由「是否存在已启用的本地库」决定（与 typed-config 路径语义一致）。
    if (!localAudioManager.entries.any((LocalAudioDbEntry e) => e.enabled)) {
      return sources;
    }

    return <String>[WordAudioSourceResolver.localAudioUrl, ...sources];
  }

  /// [sourcesByPath] 为指定 path 的**新增** local-audio 库预置子来源偏好，让
  /// 注册同步库时一次写穿（避免随后再调 setLocalAudioDbSources 二次落盘 + 二次推
  /// native）。仅对 [current] 里尚不存在的库生效；已有库的子来源以现存为准（按
  /// path 经 copyWith 继承），不被覆盖。
  Future<void> setAudioSourceConfigs(
    List<AudioSourceConfig> sources, {
    Map<String, List<LocalAudioSourcePref>> sourcesByPath =
        const <String, List<LocalAudioSourcePref>>{},
    DeleteScope scope = DeleteScope.keepLocalOnly,
  }) => _saveAudioSourceConfigs(
    localAudioManager,
    () => prefsRepo.setAudioSourceConfigs(sources),
    sources,
    sourcesByPath: sourcesByPath,
    scope: scope,
  );

  /// 写激活配置的全局音频源，不碰打开着的作品的配置（见 [LocalAudioManager.global]）。
  Future<void> _setGlobalAudioSourceConfigs(
    List<AudioSourceConfig> sources, {
    Map<String, List<LocalAudioSourcePref>> sourcesByPath =
        const <String, List<LocalAudioSourcePref>>{},
  }) => _saveAudioSourceConfigs(
    localAudioManager.global,
    () => prefsRepo.withoutWorkScope(
      () => prefsRepo.setAudioSourceConfigs(sources),
    ),
    sources,
    sourcesByPath: sourcesByPath,
    scope: DeleteScope.keepLocalOnly,
  );

  Future<void> _saveAudioSourceConfigs(
    LocalAudioManager library,
    Future<void> Function() writeSources,
    List<AudioSourceConfig> sources, {
    required Map<String, List<LocalAudioSourcePref>> sourcesByPath,
    required DeleteScope scope,
  }) async {
    await writeSources();
    final Map<String, LocalAudioDbEntry> current = <String, LocalAudioDbEntry>{
      for (final LocalAudioDbEntry db in library.entries) db.path: db,
    };
    // 在作品里移除的是那份配置的登记；激活配置还登记着同一个库就没有从本机删掉它，不写
    // 全设备删除墓碑。
    final Set<String> keptGlobally = library.isWorkSessionScoped
        ? <String>{
            for (final LocalAudioDbEntry db in library.global.entries) db.path,
          }
        : const <String>{};
    // 删除传播：本地音频源的跨设备身份是内容身份 contentId（拍板 pr3481），删除墓碑
    // 的 itemKey 也用它（HBK-AUDIT-022）——同一份库各端可以叫不同的名字，按显示名
    // 删会落到对端恰好同名的另一份库上。检测本次保存移除的本地音频源，syncEverywhere
    // 才写墓碑；读不出身份（文件不在本机且没存身份）就确认不了是哪份库，不传播并留痕。
    final Set<String> nextLocalPaths = <String>{
      for (final AudioSourceConfig s in sources)
        if (s.kind == AudioSourceKind.localAudio &&
            (s.path?.isNotEmpty ?? false))
          s.path!,
    };
    if (scope == DeleteScope.syncEverywhere) {
      for (final MapEntry<String, LocalAudioDbEntry> e in current.entries) {
        if (nextLocalPaths.contains(e.key)) continue;
        if (keptGlobally.contains(e.key)) continue;
        final String? id = await resolveLocalAudioContentId(e.value);
        if (id == null) {
          ErrorLogService.instance.log(
            'AppModel.setAudioSourceConfigs',
            'local audio "${e.value.displayName}" has no content identity; '
                'delete-everywhere not propagated',
            StackTrace.current,
          );
          continue;
        }
        await database.writeSyncDeletionTombstone(
          SyncTombstoneKind.localaudio.dbValue,
          id,
          DateTime.now().millisecondsSinceEpoch,
        );
      }
    }
    final List<LocalAudioDbEntry> nextDbs = <LocalAudioDbEntry>[
      for (final AudioSourceConfig source in sources)
        if (source.kind == AudioSourceKind.localAudio &&
            (source.path?.isNotEmpty ?? false))
          (current[source.path] ??
                  LocalAudioDbEntry(
                    path: source.path!,
                    displayName: source.displayLabel,
                    enabled: source.enabled,
                    sources:
                        sourcesByPath[source.path] ??
                        const <LocalAudioSourcePref>[],
                  ))
              .copyWith(
                displayName: source.displayLabel,
                enabled: source.enabled,
              ),
    ];
    await library.setEntries(nextDbs);
    // 新增 / 仍在的源清墓碑（防「删了又加、墓碑还在」）：按内容身份清
    // （HBK-AUDIT-022）；升级前按显示名写下的旧墓碑也一并清掉。setEntries 已从
    // 进程内缓存补上新库的身份，读登记即可。
    for (final LocalAudioDbEntry db in library.entries) {
      if (!nextLocalPaths.contains(db.path)) continue;
      for (final String key in <String>{
        db.displayName,
        if (isLocalAudioContentId(db.contentId)) db.contentId!,
      }) {
        await database.clearSyncDeletionTombstone(
          SyncTombstoneKind.localaudio.dbValue,
          key,
        );
      }
    }
    // 回收所有不再被引用的本地音频副本（含曾持久化已移除 + 拷贝但从未持久化的孤儿）。
    await library.pruneOrphans(nextDbs.map((LocalAudioDbEntry db) => db.path));
  }

  @override
  Future<String?> lookupRemoteAudio(String expression, String reading) async {
    // 远端音频是否查询由「管理音频来源」对话框里的 fushiRemote 源 enabled 决定
    // （resolveConfigured 只在该源 enabled 时才调用这里）；与词典远端开关 remoteLookupEnabled 无关。
    // await 必须收进 try：原实现直接 return 未 await 的 Future，catch 只能抓同步
    // throw，异步错误全部漏出成 uncaught。
    try {
      return await FushiRemoteLookupClient(
        repo: SyncRepository(_database),
      ).lookupAudioUrl(
        WordAudioRequest(expression: expression, reading: reading),
      );
    } on RemoteLookupUnreachableError catch (e, stack) {
      // 全部配对候选传输层不可达：记一次日志后 rethrow，让 WordAudioResolver 把
      // fushi-remote 源计入 45s 失败冷却（冷却窗内短路，不再重入、不刷屏）。
      // 「可达但无音频」不走这里，仍正常返回 null。
      ErrorLogService.instance.log('remoteAudioLookup', e, stack);
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log('remoteAudioLookup', e, stack);
      return null;
    }
  }

  // 扩展字体端点的真源（带下载去重 / 串行提交状态）：核心与 server 的字节 / 下载两路
  // 共用一个实例。目录读写要 AppModel（字体目录偏好 / 自定义字体页同一份），由本类给出。
  @override
  late final ExtensionFontApi browserExtensionFontApi =
      BrowserExtensionFontCatalog(this);

  /// 抓图取词的引擎解析：与漫画在线直读同一口径（引擎偏好 / 本机模型），但用户此刻
  /// 在浏览器里、不在 app 里——不弹任何框：Lens 只在本机已同意过上传漫画页面时才用
  /// （网页阅读器的内容就是漫画 / 书页），不做大模型重读。
  ///
  /// 引擎装配要一个能拿到 `ProviderContainer` 的 context（同
  /// [_autoOcrDownloadedMangaChapter]）；app 还没起完时抛错，这次请求失败、下次重探。
  @override
  Future<MangaStreamOcrSetup> prepareExtensionImageOcr(String workDirPath) {
    final BuildContext? context = navigatorKey.currentContext;
    if (context == null) {
      throw StateError('No navigator context to assemble OCR engines');
    }
    return prepareMangaStreamOcr(
      imageDirPath: workDirPath,
      engines: resolveMangaOcrWizardEngines(
        context: context,
        db: database,
      ).withoutAiRefinement(),
      preference: MangaOcrEnginePreferenceKey.fromKey(
        prefsRepo.mangaOcrEnginePreference,
      ),
      lensLanguage: prefsRepo.mangaOcrLanguageFor(),
      confirmLensUpload: () =>
          hasGoogleLensDisclosure(scene: GoogleLensDisclosureScene.mangaPages),
    );
  }

  /// 读 `srsProfileStoresProvider` 的委托（各配置的复习副本登记处）。AppModel 不在 Riverpod
  /// 图里，由 main.dart 在根容器建好后注入；未注入（测试 / 弹窗进程）时按「复习不可用」处理。
  @override
  SrsProfileStores Function()? srsProfileStoresReader;

  /// 在复习里打开某份配置的一条笔记（编辑页套那份配置的副本，见 `srsPushNoteEditor`）。
  /// 由 main.dart 注入；未注入时打不开（回 false）。
  @override
  Future<bool> Function(SrsMiner miner, String noteId)? srsProfileNoteOpener;

  /// 读 `ankiRepositoryProvider` 的委托（待发队列 / 自动重排 / 转发互联主机都在那条
  /// 装饰器链里）。AppModel 不在 Riverpod 图里，由 main.dart 在根容器建好后注入；没注入就访问
  /// 是装配错误（`LateInitializationError`），不退回裸后端——退回会静默绕过制卡目标。
  late final BaseAnkiRepository Function() ankiRepositoryReader;

  /// **本机用户**在 app 外的制卡入口（Windows 查词浮窗 / gal 浮窗 / Android 原生悬浮窗）
  /// 用的仓库——必须与 app 内入口是同一条装饰器链，否则 Anki 没开时卡直接丢、
  /// 不自动重排、「制卡到互联主机」不生效。
  ///
  /// 替**别的设备**制卡的入口（互联主机收转发、浏览器扩展、游戏串流）不走这里：
  /// 对端有自己的待发队列，主机侧再排一次会让「送没送到」变得不确定。
  BaseAnkiRepository get miningAnkiRepository => ankiRepositoryReader();

  /// 读 `hostMiningAnkiRepositoryProvider` 的委托，由 main.dart 注入（同上，未注入即装配错误）。
  late final BaseAnkiRepository Function() hostMiningRepositoryReader;

  /// 替浏览器扩展（`/api/mine`）/ 游戏串流等无本地制卡链的对端制卡用的仓库：裸本机后端，
  /// 走媒体制备（例句 TTS / 响度统一），并遵守本机挖词目标（目标是 Fushi 复习时落复习）。
  @override
  BaseAnkiRepository get hostMiningAnkiRepository =>
      hostMiningRepositoryReader();

  /// 读 `forwardedMiningAnkiRepositoryProvider` 的委托，由 main.dart 注入（未注入即装配错误）。
  late final BaseAnkiRepository Function() forwardedMiningRepositoryReader;

  /// 互联主机收已配对设备转发卡（`/api/mine/forward`）用的仓库：来源设备已完成媒体制备，
  /// 跳过例句 TTS 与响度统一，其余与 [hostMiningAnkiRepository] 相同。
  @override
  BaseAnkiRepository get forwardedMiningAnkiRepository =>
      forwardedMiningRepositoryReader();

  /// 修复旧版本保存的临时缓存引用后再绑定，主入口与弹窗入口共用。
  Future<void> _prepareLocalAudioForPlayback() async {
    try {
      await localAudioManager.global.migrateTemporaryReferences(
        temporaryDirectory,
      );
    } on Exception catch (error, stack) {
      // 迁移事务失败已恢复旧配置；发音库故障不能阻止用户打开书籍和诊断页。
      ErrorLogService.instance.log('AppModel.migrateLocalAudio', error, stack);
    }
    await localAudioManager.bindForNativeHandler();
  }

  /// 设置某库的子来源偏好，立即持久化并重推 native。
  Future<void> setLocalAudioDbSources(
    String path,
    List<LocalAudioSourcePref> prefs,
  ) async {
    await localAudioManager.setSourcesFor(path, prefs);
    notifyListeners();
  }

  /// 同步拉到一个远端本地音频库：把 staging 的 .db 拷进本机库目录（重建本机 path，
  /// 绝不复用远端 manifest 的绝对 path——它在本机不存在），经 [setAudioSourceConfigs]
  /// 双写 `audio_source_configs` + `local_audio_dbs` + 推 native，再还原子来源偏好
  /// 并刷 UI。
  ///
  /// 按**内容身份**去重（拍板 pr3481，`local_audio_content_id.dart`）：本机已有
  /// 同一份库（名字不同也算——`android.db` / 按子来源起的名 / 推荐包的 Japanese
  /// audio）且文件可用就跳过；名字撞了但内容不同的库换个不撞的名字登记，不再被
  /// 同名的另一份库挡住。只有一边读不出身份（悬空引用没存身份）才退回按名认。
  ///
  /// 匹配到的条目指向的库文件**本机没有**（BUG-3702：从另一台设备导入的配置
  /// 方案带来了那台设备的库引用，`.db` 本身没过来）时不跳过——把拉到的库落进
  /// 本机库目录，并**原位**改指那一条（保留它在源列表里的顺序、开关与子来源
  /// 偏好），而不是追加一条新源。否则这条悬空引用会永久挡住同步修复。
  ///
  /// 由 [SyncOrchestrator.onLocalAudioImported] 调用，故注册逻辑集中在此（拥有
  /// LocalAudioManager 的 AppModel），保持双真相源一致。
  @override
  Future<void> importSyncedLocalAudioDb(LocalAudioPackageContents c) async {
    final LocalAudioManager library = localAudioManager.global;
    final List<AudioSourceConfig> configs = _globalAudioSourceConfigs;
    final String? incomingId = isLocalAudioContentId(c.contentId)
        ? c.contentId
        : await computeLocalAudioContentIdInBackground(c.dbFile.path);
    final Map<String, LocalAudioDbEntry> entryByPath =
        <String, LocalAudioDbEntry>{
          for (final LocalAudioDbEntry e in library.entries) e.path: e,
        };
    int existingIndex = -1;
    for (int i = 0; i < configs.length; i++) {
      final AudioSourceConfig s = configs[i];
      if (s.kind != AudioSourceKind.localAudio) continue;
      final String stored = s.path ?? '';
      final bool available = await library.isAvailable(stored);
      final String? storedId = entryByPath[stored]?.contentId;
      final String? id = available
          ? await resolveLocalAudioContentId(
              LocalAudioDbEntry(
                path: stored,
                displayName: s.displayLabel,
                contentId: storedId,
              ),
            )
          : storedId;
      if (!isSameLocalAudioLibrary(
        nameA: s.displayLabel,
        contentIdA: id,
        nameB: c.displayName,
        contentIdB: incomingId,
      )) {
        continue;
      }
      if (available) return; // 本机已有这份库。
      if (existingIndex < 0) existingIndex = i;
    }
    if (!await c.dbFile.exists()) return;
    final AudioSourceConfig? existing = existingIndex < 0
        ? null
        : configs[existingIndex];
    final String label =
        existing?.displayLabel ??
        uniqueLocalAudioDisplayName(c.displayName, <String>[
          for (final AudioSourceConfig s in configs)
            if (s.kind == AudioSourceKind.localAudio) s.displayLabel,
        ]);
    final LocalAudioDbEntry entry = await library.importFile(
      c.dbFile.path,
      displayName: label,
    );
    if (existing != null) {
      final List<LocalAudioSourcePref> keptSources = library.sourcesFor(
        existing.path ?? '',
      );
      final List<LocalAudioSourcePref> sources = keptSources.isNotEmpty
          ? keptSources
          : c.sources;
      await _setGlobalAudioSourceConfigs(
        <AudioSourceConfig>[
          for (int i = 0; i < configs.length; i++)
            i == existingIndex
                ? existing.copyWith(path: entry.path)
                : configs[i],
        ],
        sourcesByPath: sources.isEmpty
            ? const <String, List<LocalAudioSourcePref>>{}
            : <String, List<LocalAudioSourcePref>>{entry.path: sources},
      );
      notifyListeners();
      return;
    }
    final AudioSourceConfig cfg = AudioSourceConfig.localAudio(
      label: label,
      path: entry.path,
      enabled: c.enabled,
    );
    // 一次写穿：把子来源偏好随新库一起 bake 进 setEntries，省掉随后再调
    // setLocalAudioDbSources 的二次 prefs 写 + 二次 native 全量重推。
    await _setGlobalAudioSourceConfigs(
      <AudioSourceConfig>[..._globalAudioSourceConfigs, cfg],
      sourcesByPath: c.sources.isEmpty
          ? const <String, List<LocalAudioSourcePref>>{}
          : <String, List<LocalAudioSourcePref>>{entry.path: c.sources},
    );
    notifyListeners();
  }

  /// [normalizeLocalAudioLibraries] 的启动包装：失败只记日志（发音库整理不能
  /// 影响启动）。
  Future<void> _normalizeLocalAudioLibrariesQuietly() async {
    try {
      await normalizeLocalAudioLibraries();
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'AppModel.normalizeLocalAudioLibraries',
        error,
        stack,
      );
    }
  }

  /// 本地音频库整理（拍板 pr3481）：先给旧版本登记的库补写内容身份，再把内容
  /// 相同的重复登记收成一条——保留源列表里靠前（优先级高）的那条，被收掉的那条
  /// 若是启用的，保留下来的那条也设为启用；被收掉的内部副本由
  /// [setAudioSourceConfigs] 的孤儿回收删掉，引用模式的用户原文件只摘登记、不删。
  ///
  /// 重复的来源：身份改成按内容之前，同步按显示名去重，新旧设备 / 新旧推荐包
  /// 混用时同一份 GB 级库会以两个名字各落一份。返回收掉的条数。
  Future<int> normalizeLocalAudioLibraries() async {
    final LocalAudioManager library = localAudioManager.global;
    await library.backfillContentIds();
    final Map<String, String> idByPath = <String, String>{
      for (final LocalAudioDbEntry e in library.entries)
        if (isLocalAudioContentId(e.contentId)) e.path: e.contentId!,
    };
    final List<AudioSourceConfig> configs = _globalAudioSourceConfigs;
    final List<AudioSourceConfig> next = <AudioSourceConfig>[];
    final Map<String, int> keptIndexById = <String, int>{};
    int removed = 0;
    for (final AudioSourceConfig s in configs) {
      final String? id = s.kind == AudioSourceKind.localAudio
          ? idByPath[s.path ?? '']
          : null;
      // 只收两边文件都在本机的重复：悬空引用的身份来自别的设备，留给同步修。
      if (id == null || !await library.isAvailable(s.path ?? '')) {
        next.add(s);
        continue;
      }
      final int? kept = keptIndexById[id];
      if (kept == null) {
        keptIndexById[id] = next.length;
        next.add(s);
        continue;
      }
      if (s.enabled && !next[kept].enabled) {
        next[kept] = next[kept].copyWith(enabled: true);
      }
      removed++;
    }
    if (removed == 0) return 0;
    await _setGlobalAudioSourceConfigs(next);
    notifyListeners();
    return removed;
  }

  // ── UI visibility (delegated) ────────────────────────────────────────

  void _setupFloatingDictHandlers() {
    FloatingDictChannel.setEventHandlers(
      onSearch: (String term) async {
        final DictionarySearchResult result = await dictionaryLookup.lookup(
          LookupQuery(rawTerm: term, maxTerms: maximumTerms),
        );
        return result;
      },
      onAnkiExport: (String word, String reading, String meaning) async {
        debugPrint('[FloatingDict] Anki export: $word / $reading');
        final BaseAnkiRepository repo = miningAnkiRepository;
        final Map<String, String> fields = <String, String>{
          'expression': word,
          'reading': reading,
          'glossary': DictionaryEntry.meaningToPlainText(meaning),
        };
        try {
          final MineOutcome outcome = await repo.mineEntry(
            rawPayloadJson: jsonEncode(fields),
            context: const AnkiMiningContext(sentence: ''),
          );
          // 牌组名由后端随成功结果带回（outcome.deckName，BUG-1549）。
          final ({
            String message,
            bool success,
            bool record,
            MineToastStatus status,
            String? detail,
          })
          described = describeMineOutcome(outcome);
          // 制卡结果走 showMine：过「制卡提示」开关。
          FushiToast.showMine(
            msg: described.message,
            status: described.status,
            detail: described.detail,
            term: word,
            reading: reading,
            // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
            action: mineResultToastAction(repo, outcome, expression: word),
          );
        } catch (e, stack) {
          ErrorLogService.instance.log('FloatingDict.ankiExport', e, stack);
          FushiToast.show(
            msg: t.card_export_failed,
            severity: ToastSeverity.error,
          );
        }
      },
    );
  }

  // ── update preferences (delegated) ───────────────────────────────────

  /// 「本版新内容」（首页卡片 / 顶栏入口 / 新内容页）的状态。要知道本机跑的版本
  /// 才能判，所以在主进程 [initialise] 读完 [packageInfo] 后才建；之前（以及没走
  /// 初始化的测试夹具）是 null——不知道版本就不提示。
  WhatsNewController? get whatsNew => _observed('whatsNew', _whatsNew);
  WhatsNewController? _whatsNew;
  Future<void> setUpdateCustomProxy(String value) async {
    await prefsRepo.setUpdateCustomProxy(value);
    // HttpClient 侧的 findProxy 请求时现读，不用通知；libtorrent 是把值
    // 固化进 session 的，改了就得重新下发。
    downloadCenter.applyEmbeddedTorrentProxy();
  }

  Future<void> setNetworkProxyMode(String value) async {
    await prefsRepo.setNetworkProxyMode(value);
    downloadCenter.applyEmbeddedTorrentProxy();
  }

  Future<void> setP2pProxyMode(String mode) async {
    await prefsRepo.setP2pProxyMode(mode);
    downloadCenter.applyEmbeddedTorrentProxy();
  }

  /// 当前真正生效的查词输入法语言；未设置时为 null。没装载就读抛：弹窗词典与悬浮词典
  /// 的根组件在 `isInitialised` 之前只画加载态，查词页在偏好装载后才建。
  String? get effectiveLookupImeLanguage {
    final String tag = prefsRepo.lookupImeLanguage;
    return tag.isEmpty ? null : tag;
  }

  /// 查词输入框希望输入法切到哪种语言（Android `EditorInfo.hintLocales`）。
  List<Locale>? get lookupImeHintLocales =>
      lookupImeHintLocalesOf(effectiveLookupImeLanguage);

  /// 漫画阅读器工具栏按钮布局：按窗口宽度取生效的那份（< [kMangaControlCompactWidth]
  /// 用窄窗布局）。
  MangaControlLayout mangaControlLayoutFor({required bool compact}) => compact
      ? prefsRepo.mangaCompactControlLayout
      : prefsRepo.mangaControlLayout;

  Future<void> setMangaControlLayoutFor({
    required bool compact,
    required MangaControlLayout layout,
  }) => compact
      ? prefsRepo.setMangaCompactControlLayout(layout)
      : prefsRepo.setMangaControlLayout(layout);

  // ── low memory mode (side effect stays here) ─────────────────────────

  Future<void> setLowMemoryMode(bool v) async {
    await prefsRepo.setPref('low_memory_mode', v);
    _applyMemoryPolicy();
    notifyListeners();
  }

  void _applyMemoryPolicy() {
    final imageCache = PaintingBinding.instance.imageCache;
    if (prefsRepo.lowMemoryMode) {
      imageCache.maximumSize = 50;
      imageCache.maximumSizeBytes = 20 << 20; // 20 MB
    } else {
      imageCache.maximumSize = 1000;
      imageCache.maximumSizeBytes = 100 << 20; // 100 MB
    }
    // 诊断（2026-09-22）：小内存模式是用户用来换取视频不卡的那个开关，代价落在查词
    // 上。把它当前的**实际**预算记进时间轴，排查时不必再反推用户开了什么——三级词典
    // 缓存的预算由 [DictionaryRepository] 按同一个 isLowMemory 闭包决定，热槽与停驻
    // realm 则由 [DictionaryPopupController] 按同一个标志决定。
    final String slots = prefsRepo.lowMemoryMode ? 'disabled' : 'enabled';
    videoDiag(
      VideoDiagCategory.memory,
      VideoDiagLevel.info,
      'policy low-memory=${prefsRepo.lowMemoryMode} '
      'imageCache=${imageCache.maximumSize}/'
      '${imageCache.maximumSizeBytes >> 20}MB '
      'warm-slot=$slots parked-realms=$slots',
    );
  }
}

/// [AppModel] 给自动备份的宿主实现（备份服务、导出锁、复习库快照、失败提示）。
class _AppAutoBackupHost implements AutoBackupHost {
  _AppAutoBackupHost(this._app);

  final AppModel _app;

  @override
  String get databaseDirectory => _app.databaseDirectory.path;

  @override
  AutoBackupSettings readSettings() =>
      readAutoBackupSettings(_app.prefsRepo.get);

  @override
  bool get supportsCustomFolder => autoBackupSupportsCustomFolder;

  @override
  BackupService createBackupService() => _app.createBackupService();

  @override
  bool get databaseAvailable => _app.autoBackupDatabaseAvailable;

  @override
  bool get backupExportActive => _app.backupExportActive;

  @override
  Object? beginBackupExport() => _app.beginBackupExport();

  @override
  void endBackupExport(Object token) => _app.endBackupExport(token);

  @override
  void reportBackupExportProgress(double fraction) =>
      _app.reportBackupExportProgress(fraction);

  @override
  String? srsUnavailableReason() {
    final SrsGenState state = SrsGen4Migration.status(databaseDirectory).state;
    return state == SrsGenState.ready ? null : state.wire;
  }

  @override
  Future<Future<void> Function(String destPath)?> srsSnapshotWriter() async {
    // 复习库还在等升级等：开库会抛，旧代数据在它自己的文件里原样不动，操作前还原点只带主库。
    if (srsUnavailableReason() != null) return null;
    final SrsStorage? storage = await _app.srsStorageForBackup();
    if (storage == null) return null;
    return (String destPath) async =>
        storage.core.snapshotInto(destPath, stripDeviceLocal: false);
  }

  @override
  void notifyFailure(String reason) => FushiToast.show(
    msg: t.auto_backup_failed_notice(reason: autoBackupErrorText(reason)),
    severity: ToastSeverity.error,
  );

  @override
  void notifyPreOperationFailure(String reason) => FushiToast.show(
    msg: t.restore_points_pre_operation_failed(
      reason: autoBackupErrorText(reason),
    ),
    severity: ToastSeverity.warning,
  );

  @override
  late final BackupFolderPlatform mirrorPlatform =
      currentBackupFolderPlatform();

  /// 写进还原点 / 副本元数据的是设备键（同步设备 id 的 sha1 前缀），不是原始 id：副本在共用文件夹 /
  /// 云端，原始 id 不必露出去。
  @override
  Future<({String id, String name})> deviceIdentity() async => (
    id: backupDeviceKey(
      await SyncRepository(_app.database).getOrCreateDeviceId(),
    ),
    name: await resolveInterconnectDeviceName(_app.platformServices.deviceInfo),
  );

  @override
  Future<void> saveMirrorFolder(AutoBackupMirrorFolder folder) =>
      writeAutoBackupSettings(
        _app.prefsRepo.setPrefs,
        _app.autoBackup.settings.copyWith(mirrorFolder: () => folder),
      );

  @override
  void notifyMirrorFailure(AutoBackupMirrorKind kind, String reason) =>
      FushiToast.show(
        msg: switch (kind) {
          AutoBackupMirrorKind.folder => t.auto_backup_mirror_failed(
            reason: autoBackupErrorText(reason),
          ),
          AutoBackupMirrorKind.cloud => t.auto_backup_cloud_failed(
            reason: autoBackupErrorText(reason),
          ),
          AutoBackupMirrorKind.server => t.auto_backup_server_failed(
            reason: autoBackupErrorText(reason),
          ),
        },
        severity: ToastSeverity.warning,
      );

  /// 云端副本支持的后端（D9）：OneDrive 不在内；互联自第四期起是单独的服务器副本（D12），不再当云端。
  static const Set<SyncBackendType> _cloudBackupBackends = <SyncBackendType>{
    SyncBackendType.googleDrive,
    SyncBackendType.dropbox,
    SyncBackendType.webDav,
    SyncBackendType.ftp,
    SyncBackendType.sftp,
  };

  static String _cloudBackendLabel(SyncBackendType type) => switch (type) {
    SyncBackendType.googleDrive => t.sync_backend_google_drive,
    SyncBackendType.fushiServer => t.sync_backend_fushi_server,
    SyncBackendType.webDav => t.sync_backend_webdav,
    SyncBackendType.oneDrive => t.sync_backend_onedrive,
    SyncBackendType.dropbox => t.sync_backend_dropbox,
    SyncBackendType.ftp => t.sync_backend_ftp,
    SyncBackendType.sftp => t.sync_backend_sftp,
  };

  /// 后端异常 → 云端副本错误码。先按类型认鉴权 / 连不上，其余看消息里的限流 / 空间字样
  /// （[classifyCloudBackupErrorText]：限流算连不上、只有空间满了才算配额），消息本身不往外传（可能带服务器
  /// 地址 / 响应正文）。
  static String _classifyCloudError(Object error) {
    if (error is SyncAuthError) return kBackupMirrorErrorCloudAuth;
    if (error is SyncPeerUnreachableError ||
        error is SocketException ||
        error is TimeoutException ||
        error is HttpException) {
      return kBackupMirrorErrorCloudUnreachable;
    }
    return classifyCloudBackupErrorText('$error');
  }

  /// 云端副本目标键里的账号 / 服务器身份（[cloudBackupTargetKey] 只存它的哈希）：Google Drive / Dropbox 是
  /// 登录账号的邮箱，WebDAV 是地址 + 用户名，FTP / SFTP 是主机 + 端口 + 用户名，互联是主机的证书指纹（没有
  /// 就用地址）。查不出来返回 null（键只用后端类型）。
  static Future<String?> _cloudAccountIdentity(
    SyncChannel channel,
    SyncRepository repo,
  ) async {
    String? join(List<String?> parts) {
      final String? head = parts.first?.trim();
      if (head == null || head.isEmpty) return null;
      return parts.map((String? e) => e?.trim() ?? '').join('|');
    }

    try {
      switch (channel.type) {
        case SyncBackendType.webDav:
          return join(<String?>[
            await repo.getWebDavUrl(),
            await repo.getWebDavUsername(),
          ]);
        case SyncBackendType.ftp:
          return join(<String?>[
            await repo.getFtpHost(),
            '${await repo.getFtpPort()}',
            await repo.getFtpUsername(),
          ]);
        case SyncBackendType.sftp:
          return join(<String?>[
            await repo.getSftpHost(),
            '${await repo.getSftpPort()}',
            await repo.getSftpUsername(),
          ]);
        case SyncBackendType.fushiServer:
          // 互联不是云端副本的后端（[_cloudBackupBackends]），它的副本是服务器副本，目标键在 [serverTarget]。
          return null;
        case SyncBackendType.googleDrive:
        case SyncBackendType.dropbox:
        case SyncBackendType.oneDrive:
          return await channel.backend.currentEmail;
      }
    } on Object catch (e) {
      debugPrint(
        'AutoBackup: cloud account identity unavailable: ${e.runtimeType}',
      );
      return null;
    }
  }

  /// 云端副本用的通道：已开的同步通道里第一条支持的云后端（互联不算，见 [_serverBackupChannel]）。
  Future<SyncChannel?> _cloudBackupChannel(SyncRepository repo) async {
    for (final SyncChannel c in await enabledSyncChannelBackends(repo)) {
      if (_cloudBackupBackends.contains(c.type)) return c;
    }
    return null;
  }

  @override
  Future<String?> cloudBackendLabel() async {
    final SyncChannel? channel = await _cloudBackupChannel(
      SyncRepository(_app.database),
    );
    return channel == null ? null : _cloudBackendLabel(channel.type);
  }

  /// 没有支持的后端返回 null；配置了但登录不上 / 连不上抛 [BackupMirrorException]（错误码按
  /// [_classifyCloudError]，原文只把类型名写进调试日志）。
  @override
  Future<AutoBackupMirrorTarget?> cloudTarget() async {
    final SyncRepository repo = SyncRepository(_app.database);
    final SyncChannel? channel = await _cloudBackupChannel(repo);
    if (channel == null) return null;
    final SyncRemote backend = channel.backend;
    // 后端是带可变状态（令牌、folder-id 缓存）的进程级单例：每一次调用都和同步一样独占这条通道。
    final Set<String> resources = <String>{
      syncChannelResource(syncChannelScopeOf(backend)),
    };
    final bool signedIn;
    try {
      signedIn = await syncResourceLocks.withResources<bool>(
        resources,
        () => backend.restoreAuth(repo),
      );
    } on Object catch (e) {
      final String code = _classifyCloudError(e);
      debugPrint('AutoBackup: cloud sign-in failed: ${e.runtimeType} -> $code');
      throw BackupMirrorException(code);
    }
    if (!signedIn) {
      throw const BackupMirrorException(kBackupMirrorErrorCloudAuth);
    }
    final String key = cloudBackupTargetKey(
      channel.type.name,
      await _cloudAccountIdentity(channel, repo),
    );
    final ({String id, String name}) device = await deviceIdentity();
    Future<T> guard<T>(Future<T> Function() body, {required bool idempotent}) =>
        syncResourceLocks.withResources<T>(
          resources,
          () => idempotent ? retryTransientSync<T>(body) : body(),
        );
    return AutoBackupMirrorTarget(
      kind: AutoBackupMirrorKind.cloud,
      key: key,
      label: _cloudBackendLabel(channel.type),
      policy: kCloudBackupRetention,
      open: () async => BackupFolderSession(
        mirror: SyncAssetStoreBackupMirror(
          store: backend,
          namespace: () async {
            // FTP / SFTP / WebDAV 的 ensureNamespace 不建同步根，先确保它在。
            final SyncBackend? store = fileStoreOf(backend);
            if (store != null) {
              return withSyncRoot(
                store,
                repo,
                (String _) => store.ensureNamespace(kCloudBackupNamespace),
              );
            }
            await backend.findOrCreateRootFolder();
            return backend.ensureNamespace(kCloudBackupNamespace);
          },
          deviceFolder: device.id,
          guard: guard,
          classify: _classifyCloudError,
        ),
      ),
    );
  }

  @override
  Future<bool> networkUnmetered() => currentNetworkUnmetered();

  /// 服务器副本用的通道（D12）：同步真正用的那条互联通道（[enabledSyncChannelBackends] 里的互联通道：
  /// 互联总开关开着，或备份后端选的就是互联）。互联后端是进程级单例，候选地址里能连上的那台 host 就是同步
  /// 在用的那台。
  Future<SyncChannel?> _serverBackupChannel(SyncRepository repo) async {
    for (final SyncChannel c in await enabledSyncChannelBackends(repo)) {
      if (c.isInterconnect) return c;
    }
    return null;
  }

  /// 配对记下的服务器名：[hostIdentity] 那台 host（按 [HostIdentityBook] 归一）的设备名，否则第一条启用的、有设备名的
  /// 地址；都没有用通用名。
  static Future<String> _serverName(
    SyncRepository repo, {
    String? hostIdentity,
  }) async {
    final HostIdentityBook<FushiClientUrl> book = await repo
        .getHostIdentityBook();
    String? named(Iterable<FushiClientUrl> candidates) {
      for (final FushiClientUrl u in candidates) {
        final String? name = u.deviceName?.trim();
        if (name != null && name.isNotEmpty) return name;
      }
      return null;
    }

    return (hostIdentity == null
            ? null
            : named(
                book.rows.where(
                  (FushiClientUrl u) => book.identityOf(u)?.key == hostIdentity,
                ),
              )) ??
        named(book.rows.where((FushiClientUrl u) => u.enabled)) ??
        t.sync_backend_fushi_server;
  }

  /// 与 [serverTarget] 认同一台 host：互联会话已经选定 host 时按它的身份取名（[serverTarget] 的标签也这么取），
  /// 还没选定（不为了显示名字去选路 / 联网）才退到第一条有名字的启用地址。
  @override
  Future<String?> serverLabel() async {
    final SyncRepository repo = SyncRepository(_app.database);
    final SyncChannel? channel = await _serverBackupChannel(repo);
    if (channel == null) return null;
    final SyncRemote backend = channel.backend;
    return _serverName(
      repo,
      hostIdentity: liveHostOf(backend)?.resolvedHostIdentity,
    );
  }

  /// 没有互联通道返回 null；配对失效 / 连不上抛 [BackupMirrorException]（与云端同一套错误归类）。目标键是
  /// 所连 host 的身份（由 [liveHostOf] 取连接身份：配对的 hostId，老条目退到地址）的哈希。
  @override
  Future<AutoBackupMirrorTarget?> serverTarget() async {
    final SyncRepository repo = SyncRepository(_app.database);
    final SyncChannel? channel = await _serverBackupChannel(repo);
    if (channel == null) return null;
    final SyncRemote backend = channel.backend;
    final Set<String> resources = <String>{
      syncChannelResource(syncChannelScopeOf(backend)),
    };
    final String? identity;
    try {
      identity = await syncResourceLocks.withResources<String?>(
        resources,
        () async {
          if (!await backend.restoreAuth(repo)) {
            throw const BackupMirrorException(kBackupMirrorErrorCloudAuth);
          }
          return await liveHostOf(backend)?.connectedHostIdentity();
        },
      );
    } on BackupMirrorException {
      rethrow;
    } on Object catch (e) {
      final String code = _classifyCloudError(e);
      debugPrint(
        'AutoBackup: server sign-in failed: ${e.runtimeType} -> $code',
      );
      throw BackupMirrorException(code);
    }
    final ({String id, String name}) device = await deviceIdentity();
    Future<T> guard<T>(Future<T> Function() body, {required bool idempotent}) =>
        syncResourceLocks.withResources<T>(
          resources,
          () => idempotent ? retryTransientSync<T>(body) : body(),
        );
    return AutoBackupMirrorTarget(
      kind: AutoBackupMirrorKind.server,
      key: serverBackupTargetKey(identity),
      label: await _serverName(repo, hostIdentity: identity),
      policy: kServerBackupRetention,
      open: () async => BackupFolderSession(
        mirror: SyncAssetStoreBackupMirror(
          store: backend,
          namespace: () async {
            await backend.findOrCreateRootFolder();
            return backend.ensureNamespace(kCloudBackupNamespace);
          },
          deviceFolder: device.id,
          guard: guard,
          classify: _classifyCloudError,
        ),
      ),
    );
  }
}

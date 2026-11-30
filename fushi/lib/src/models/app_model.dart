import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

// archive/archive_io moved to DictionaryImportManager
// audio_service moved to AudioController
// external_app_launcher moved to AnkiIntegration
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/anki/mined_card_tap_policy.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/corpus/library_corpus_service.dart';
import 'package:fushi/src/leaderboard/leaderboard_paired_login.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/import/import_inbox.dart';
import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart'
    show SourceLibraryScanner, applyBlurayDiscCollectionArtwork;
import 'package:fushi/src/models/asset_licenses.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/adaptive/nav_bar_style.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/derived_value_listenable.dart';
import 'package:fushi/src/updates/host_self_update_service.dart';
import 'package:fushi/src/updates/local_update_notifier.dart';
import 'package:fushi/src/updates/update_check_scheduler.dart';
import 'package:fushi/src/updates/whats_new.dart';
import 'package:fushi/src/utils/misc/build_version.dart'
    show resolveCurrentAppVersion;
import 'package:fushi/src/updates/app_update_check.dart';
import 'package:fushi/src/updates/usage_heartbeat.dart';
import 'package:fushi_engine/media/metadata/books/rakuten_books.dart'
    show RakutenBooksCredentials;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart'
    show isMediaServerVideoPath;
import 'package:fushi_engine/media/video/media_server/media_server_client_identity.dart'
    show mediaServerClientIdentity, resolveMediaServerClientIdentity;
import 'package:fushi_engine/media/video/disc/legacy_disc_stream_rows.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi/src/media/video/video_resume.dart';
import 'package:fushi/src/media/video/airing_calendar_loader.dart'
    show AiringCalendarHost;
import 'package:fushi_engine/media/video/video_local_files.dart'
    show videoBookDiscTitlePath, videoBookEpisodePath;
import 'package:fushi_engine/media/video/video_storage.dart' show VideoStorage;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show YoutubeManifestException;
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/update_probes.dart';
import 'package:fushi/src/updates/video_library_update_probe.dart';
import 'package:fushi/src/media/video/online/video_online_sources_gate.dart'
    show isVideoOnlineSourcesAvailable;
import 'package:fushi/src/media/favorites/favorite_video_origin.dart'
    show FavoriteVideoOriginSources;
import 'package:fushi/src/sync/remote_library_cache.dart'
    show RemoteLibraryCache;
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show resolveSubtitleDownloadLanguage;
import 'package:fushi/src/pages/implementations/updates_center_open.dart';
import 'package:fushi/src/feedback/feedback_reply_alerts.dart'
    show feedbackReplyNotificationsEnabled;
import 'package:fushi/src/feedback/feedback_reply_state.dart'
    show decodeFeedbackNotificationPayload;
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart'
    show openFeedbackTicket;
import 'package:fushi/src/updates/update_notifier.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsDayContext, SrsGen4Migration, SrsGenState;
import 'package:path/path.dart' as path;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:remove_emoji/remove_emoji.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';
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
import 'package:fushi/src/media/video/video_immersive_mode.dart';
import 'package:fushi/src/media/video/video_playlist_order.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart'
    show VideoHdrOutputMode;
import 'package:fushi/src/media/video/video_screenshot_destination.dart';
import 'package:fushi/src/pages/implementations/dictionary_dialog_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_import_action.dart';
import 'package:fushi/src/pages/implementations/example_sentences_dialog_page.dart';
import 'package:fushi/src/pages/implementations/open_stash_dialog_page.dart';
import 'package:fushi/src/pages/implementations/profile_management_page.dart';
import 'package:fushi/src/pages/implementations/text_segmentation_dialog_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/section_tab_order.dart'
    show
        PrefsSectionTabOrderStore,
        SectionTabOrderStore,
        sectionTabOrderAppFallback;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi/src/utils/misc/update_check_cache.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi/src/utils/misc/word_audio_resolver.dart';
import 'package:fushi/src/utils/popup_theme_css.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';
import 'package:fushi/src/media/collections/library_organize_runner.dart'
    show LibraryOrganizeAutoHost, installLibraryOrganizeAutomatic;
import 'package:fushi/src/media/library_curate/library_curate_auto.dart'
    show LibraryCurateAutoHost, installLibraryCurateAutomatic;
import 'package:fushi/src/media/collections/collection_ai_order.dart'
    show installCollectionAiOrderSettings;
import 'package:fushi/src/media/override_thumbnail_migration.dart';
import 'package:fushi_engine/ai/ai_video_search_assistant.dart';
import 'package:fushi_engine/ai/ai_relay.dart' show aiRelayTransport;
import 'package:fushi/src/ai/ai_interconnect_relay.dart';
import 'package:fushi/src/models/dictionary_download_controller.dart';
import 'package:fushi/src/models/dictionary_format_upgrade.dart';
import 'package:fushi/src/models/dictionary_download_resume.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/onboarding/recommended_pack_tutorial_state.dart';
import 'package:fushi/src/second_screen/second_screen_controller.dart';
import 'package:fushi/src/second_screen/second_screen_host.dart';
import 'package:fushi/src/srs/srs_app_host.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_generation_kind.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi/src/srs/srs_profile_stores.dart';
import 'package:fushi/src/srs/srs_storage_host.dart';
import 'package:fushi/src/srs/srs_write_relay.dart';
import 'package:fushi/src/srs/srs_write_relay_channel.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/srs/srs_review_layout.dart';
import 'package:fushi/src/models/home_dashboard_panel.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/storage/android_stray_library_merge.dart';
import 'package:fushi/src/storage/library_content_audit.dart';
import 'package:fushi/src/storage/library_sentinel.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/books_directory.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi/src/storage/download_root_migrator.dart';
import 'package:fushi/src/storage/export_directory.dart';
import 'package:fushi/src/storage/installer_data_root_bootstrap.dart';
import 'package:fushi/src/storage/sandbox_relocation.dart';
import 'package:fushi/src/storage/storage_usage_service.dart'
    show StorageUsageService;
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/startup/startup_timeline.dart';
import 'package:fushi/src/utils/misc/channel_constants.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';
import 'package:fushi/src/utils/misc/lookup_input_limits.dart';
import 'package:fushi/src/utils/net/app_network_bindings.dart';
import 'package:fushi/src/media/drag_drop/desktop_drop_reinitializer.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart'
    show writeDictionaryMediaCache;
import 'package:fushi/src/pages/implementations/popup_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart'
    show
        ExtensionDictionaryFont,
        browserExtensionDictionaryFont,
        browserExtensionDictionaryFontForView,
        popupKanjiCardNamesIn;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/anki/anki_settings_drift_store.dart';
import 'package:fushi/src/anki/anki_media_dedup_runner.dart';
import 'package:fushi/src/media/floating_dict_channel.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/models/app_ui_font_chain.dart';
import 'package:fushi/src/sync/browser_extension_font_catalog.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/srs/ankiconnect/srs_ankiconnect_endpoint.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi/src/pdf/pdf_importer.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/dictionary/dict_resource_materializer.dart';
import 'package:fushi/src/dictionary/dictionary_file_health.dart';
import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi/src/dictionary/transform_description_locale.dart';
import 'package:fushi/src/reader/dictionary_style_css.dart';
import 'package:fushi/src/reader/eink_full_refresh.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/lookup/advanced_mining_handoff.dart';
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/lookup/browser_extension_installer.dart';
import 'package:fushi/src/lookup/effective_lookup_size.dart';
import 'package:fushi/src/lookup/lookup_edge_punctuation.dart';
export 'package:fushi/src/lookup/lookup_edge_punctuation.dart'
    show leadingPunctuationStripUnits;
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/lookup_ime_channel.dart';
import 'package:fushi/src/lookup/lookup_ime_language.dart';
import 'package:fushi/src/lookup/lookup_match_measure.dart'
    show LookupMatchSearchHost;
import 'package:fushi/src/media/tracking/tracking_series_card_open.dart'
    show TrackingSeriesCardHost;
import 'package:fushi/src/lookup/overlay_stat_source.dart';
import 'package:fushi/src/lookup/popup_ui_scale.dart';
import 'package:fushi_engine/models/dictionary_directory.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/media_history_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/media/manga/library/manga_tracking_progress.dart';
import 'package:fushi/src/media/tracking/book_link_hints.dart';
import 'package:fushi/src/media/tracking/plugin/bangumi_token_migration.dart';
import 'package:fushi/src/media/tracking/plugin/plugin_tracking_provider.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_engine.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_gate.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_manager.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/novel/online/lnreader_cloudflare.dart';
import 'package:fushi/src/media/novel/online/lnreader_fetch_bridge.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_runtime.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_online_manga_host_reader.dart';
import 'package:fushi_engine/sync/online_library_sync.dart'
    show OnlineLibraryParticipant;
import 'package:fushi_engine/sync/online_manga_host_reader.dart'
    show OnlineMangaHostReader;
import 'package:fushi/src/media/manga/kavita/kavita_library_adapter.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_reshelf.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/web/web_comic_runtime_adapter.dart';
import 'package:fushi/src/media/manga/download/manga_download_auto_ocr.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart'
    show deleteRemovedMangaOcrModelDirs;
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart'
    show GoogleLensDisclosureScene, hasGoogleLensDisclosure;
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart'
    show MangaStreamOcrSetup, prepareMangaStreamOcr;
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime_factory.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_client.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_volume_downloader.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/download_timeouts.dart';
import 'package:fushi/src/media/torrent/download_relocate_service.dart';
import 'package:fushi_engine/media/torrent/download_save_root.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_client.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host_slot.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_worker.dart'
    show
        EmbeddedTorrentHostOpenArgs,
        EmbeddedTorrentWorkerClosed,
        EmbeddedTorrentWorkerError;
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/qbittorrent_client.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart'
    show kEmbeddedTorrentFastResumeExtension;
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_engine/media/torrent/torrent_network_diagnosis.dart';
import 'package:fushi_engine/media/torrent/public_trackers.dart';
import 'package:fushi_engine/utils/net/fake_ip_dns.dart';
import 'package:fushi_torrent/fushi_torrent.dart' show FtSessionStatus;
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_legacy_migration.dart';
import 'package:fushi_engine/media/torrent/bt_site_parser_rule.dart';
import 'package:fushi_engine/media/torrent/bt_site_probe.dart';
import 'package:fushi_engine/media/torrent/bt_site_providers.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_auto_disable.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi/src/media/torrent/anime_download_importer.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_api.dart'
    show AudiobookshelfApi;
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_models.dart'
    show AudiobookshelfTokens;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/discovery/direct_link_download.dart';
import 'package:fushi/src/media/discovery/download_gateway_challenge_gate.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_executor.dart';
import 'package:fushi/src/media/downloads/download_keep_alive_bindings.dart';
import 'package:fushi/src/media/discovery/import/discovery_import_production.dart';
import 'package:fushi/src/media/discovery/media_discovery_service.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/media/discovery/alist_site_config.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/audiobook/remote/audiobookshelf_api_registry.dart';
import 'package:fushi/src/media/audiobook/remote/audiobookshelf_remote_playback.dart';
import 'package:fushi/src/media/discovery/audiobookshelf_server_config.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/media/discovery/sources/alist_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/audiobookshelf_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/core_audio_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/nyaa_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/opds_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/shinnku_discovery_source.dart';
import 'package:fushi/src/media/torrent/anime_download_plan.dart';
import 'package:fushi/src/media/torrent/anime_download_service.dart';
import 'package:fushi/src/media/torrent/anime_download_subtitle_resolver.dart';
import 'package:fushi/src/media/torrent/anime_download_subscription.dart';
import 'package:fushi/src/media/video/browser_video_study_bridge.dart';
import 'package:fushi/src/media/video/dandanplay_client.dart';
import 'package:fushi/src/media/video/video_lua_capability.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_runtime.dart';
import 'package:fushi_engine/media/video/download/download_confirmed_identity.dart'
    show DownloadConfirmedIdentityResolver;
import 'package:fushi/src/media/downloads/video_download_pipeline_runtime.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/scraped_work_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/download_subtitle_retry.dart';
import 'package:fushi_engine/media/video/subtitle/library_video_subtitle_backfill.dart';
import 'package:fushi_engine/ai/ai_video_identity_assistant.dart';
import 'package:fushi/src/media/video/scraper/tmdb_default_key.dart';
import 'package:fushi/src/media/video/subtitle/configured_subtitle_providers.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/organize/video_filename_organize_service.dart'
    show
        VideoFilenameOrganizeService,
        videoFilenameOrganizeShouldConsultBackend;
import 'package:fushi_engine/media/video/video_path_migration.dart'
    show DownloadRelocation;
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/media/video/video_custom_action_bindings.dart';
import 'package:fushi/src/media/video/video_immersive_control_layout.dart';
import 'package:fushi/src/media/video/video_subtitle_mask_config.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:fushi_engine/media/tracking/tracking_provider.dart'
    show TrackingProvider;
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:fushi_engine/media/tracking/remote_anime_link.dart';
import 'package:fushi_engine/media/video/metadata/anime_identity_mapping.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart'
    show VideoSourceScrapeTaskController;
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi/src/asr_host/asr_host.dart'
    show
        MossBackendPreference,
        VideoSubtitleLanguage,
        VideoSubtitleSegmenterMode,
        appMossProvisionStatus,
        createAsrTranscriptionService,
        isAsrSupported,
        resolveAppVideoSubtitleRecognizer;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show isDefaultVideoSubtitlePipelineOutput, videoSubtitleJobsRootUnder;
import 'package:fushi/src/media/audiobook/audiobook_auto_transcribe.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show BookAudiobookTranscribePort, folderImportTranscribeEnabled;
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart'
    show
        importDiscoveryAudiobook,
        importDiscoverySubtitleAudiobook,
        importTranscribedAudiobook,
        isDuplicateDiscoveryAudiobookContent;
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi/src/sync/app_download_host.dart';
import 'package:fushi/src/sync/online_library_items.dart'
    show AppOnlineLibraryParticipant;
import 'package:fushi/src/sync/interconnect_host_channel.dart'
    show InterconnectHostRef;
import 'package:fushi/src/sync/app_peer_torrent_engine.dart';
import 'package:fushi/src/sync/interconnect_torrent_engine_backend.dart';
import 'package:fushi/src/ai/agent/ai_agent_assistant_host.dart'
    show createAppAssistantHost;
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
import 'package:fushi/src/sync/interconnect_sync_backend.dart'
    show InterconnectSyncBackend;
import 'package:fushi/src/sync/sync_resource_locks.dart'
    show syncChannelResource, syncResourceLocks;
import 'package:fushi/src/sync/sync_transient_error.dart'
    show retryTransientSync;
import 'package:fushi_engine/sync/interconnect_device_name.dart'
    show resolveInterconnectDeviceName;
import 'package:fushi/src/sync/auto_backup/restore_point_actions.dart'
    show RestorePointActionsHost;
import 'package:fushi_engine/srs/srs_media_store.dart' show SrsMediaStore;
import 'package:fushi/src/sync/deletion_prompt.dart';
import 'package:fushi_engine/asr/asr_host_job_runner.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_engine/sync/host_jobs/file_content_hash_cache.dart';
import 'package:fushi_engine/sync/host_jobs/host_audiobook_inputs.dart';
import 'package:fushi_engine/sync/host_jobs/host_input_matcher.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_runner.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/fushi_api_access_policy.dart';
import 'package:fushi/src/sync/app_host_services.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/interconnect_source_share_kinds.dart';
import 'package:fushi/src/sync/interconnect_source_share_sync.dart'
    show AppInterconnectSourceShareHost;
import 'package:fushi/src/sync/game_stream_library_host.dart';
import 'package:fushi/src/sync/game_stream_mining.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_conflict_prompter.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/media/video/media_server/media_server_route_failover.dart';
import 'package:fushi/src/sync/plex_settings_widget.dart'
    show mediaServerRouteFailoverForRepository;
import 'package:fushi/src/media/video/media_server/media_server_library.dart'
    show mediaServerTrackingEpisodeOf;
import 'package:fushi/src/sync/sync_state_apply_lock.dart';
import 'package:fushi/src/sync/video_remote_host.dart';
import 'package:fushi/src/sync/video_remote_library_port.dart';
import 'package:fushi/src/models/theme_notifier.dart' as theme_notifier;
import 'package:fushi/src/models/theme_notifier.dart'
    show
        ThemeNotifier,
        CustomThemeEntry,
        ThemePreset,
        ThemeAccentOverrideSource;
// TODO-930: re-export the multi-theme value type so `fushi/models.dart`
// consumers (theme swatch row, CustomThemePage) can name it.
export 'package:fushi/src/models/theme_notifier.dart'
    show CustomThemeEntry, ThemePreset, ThemeAccentOverrideSource;
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_stage_plan.dart'
    show MusicAssRenderPreference;
import 'package:fushi/src/media/music/lyrics/lrclib_client.dart';
import 'package:fushi/src/media/music/download_release_audio_intake.dart';
import 'package:fushi/src/media/music/music_view_style.dart'
    show MusicViewStyleStore;
import 'package:fushi/src/media/music/lyrics/lyrics_provider_list.dart';
import 'package:fushi/src/media/music/lyrics/music_desktop_lyrics_surface.dart';
import 'package:fushi/src/media/music/lyrics/music_lookup_pause.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/metadata/music_scrape_service.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart'
    show watchMediaNsfwSnapshot;
import 'package:fushi/src/media/music/apple_music/apple_music_account.dart';
import 'package:fushi/src/media/music/apple_music/apple_music_favorites.dart';
import 'package:fushi/src/media/music/server/music_servers.dart'
    show
        appleMusicTokenSource,
        loadMusicServerBindings,
        musicServerBitrateLimit;
import 'package:fushi/src/media/music/server/music_server_playback_reporter.dart';
import 'package:fushi/src/media/music/server/music_server_track_ref.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show
        MusicServerBrowser,
        MusicServerItemKind,
        MusicHostLyrics,
        MusicServerLyrics,
        MusicServerLyricsProvider;
import 'package:fushi/src/media/music/server/music_server_favorites.dart'
    show MusicServerFavoriteStore, MusicServerTrackFavorites;
import 'package:fushi/src/media/music/server/music_server_loudness_measurer.dart'
    show MusicServerLoudnessMeasurer, musicServerMeasuredLoudness;
import 'package:fushi/src/media/music/server/music_server_offline_queue.dart'
    show MusicServerOfflineQueue, musicServerUnreachable;
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinTransportException;
import 'package:fushi_engine/media/music/apple_music/apple_music_catalog_client.dart'
    show AppleMusicCatalogClient;
import 'package:fushi_engine/media/music/apple_music/apple_music_personal_client.dart'
    show AppleMusicPersonalClient;
import 'package:fushi/src/media/music/apple_music/apple_music_bridge.dart'
    show createAppleMusicBridge;
import 'package:fushi/src/media/music/apple_music/apple_music_output_backend.dart'
    show appleMusicBackendRoute;
import 'package:fushi/src/media/music/music_crossfade.dart';
import 'package:fushi/src/media/music/music_routing_backend.dart';
import 'package:fushi/src/media/music/music_audio_effects.dart';
import 'package:fushi/src/media/music/music_audio_effects_host.dart';
import 'package:fushi/src/media/music/music_audio_effects_prefs.dart';
import 'package:fushi/src/media/music/music_study_tracker.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_plugin_quality_host.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_library_scanner.dart'
    show onMusicSourceScanned;
import 'package:fushi/src/media/source_library/game_source_scanner.dart'
    show onGameSourceScanned;
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi/src/media/music/video_audio_to_music_migration.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart'
    show defaultVideoSubtitleJobsRoot;
import 'package:fushi/src/media/music/music_loudness_scanner.dart';
import 'package:fushi/src/media/music/metadata/music_video_auto_match.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/mpv_music_output_backend.dart';
import 'package:fushi_music/fushi_music.dart'
    show InstalledMusicPlugin, MusicPluginManager, MusicPluginQuality;
import 'package:fushi/src/media/music/plugin/music_plugin_gate.dart';
import 'package:fushi/src/media/music/plugin/music_plugin_relay_client.dart';
import 'package:fushi/src/media/music/plugin/music_plugin_relay_host.dart';
import 'package:fushi/src/media/favorites/web_video_favorite.dart'
    show ExtensionVideoFavoriteRequest, handleExtensionVideoFavorite;
import 'package:fushi/src/media/music/plugin/music_plugin_favorites.dart';
import 'package:fushi/src/media/music/plugin/music_plugins.dart';
import 'package:fushi/src/media/music/music_remote_media.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show InterconnectMusicHostLyrics, InterconnectMusicHosts;
import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show MusicServerBinding, musicServerBindingLoader;
import 'package:fushi/src/media/music/server/music_server_download_index.dart';
import 'package:fushi/src/media/music/metadata/music_video_service.dart'
    show AppMusicHostVideoMatcher, MusicVideoService;
import 'package:fushi/src/media/music/server/youtube_music_gate.dart'
    show isYoutubeMusicSourceAvailable;
import 'package:fushi/src/media/music/server/music_server_loudness_resolver.dart'
    show BindingMusicServerLoudnessResolver, musicServerLoudnessResolver;
import 'package:fushi/src/media/music/plugin/music_plugin_vault_key.dart';
import 'package:fushi/src/media/audiobook/audiobook_material_service.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_context.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_host.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_style.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_routing.dart';
import 'package:fushi/src/media/listening_reminder.dart'
    show kListeningReminderNotificationPayload;
import 'package:fushi/src/migration/migration_readonly.dart';
import 'package:fushi/src/migration/migration_target_channel.dart';
import 'package:fushi/src/models/audio_source_config.dart';
import 'package:fushi/src/models/dictionary_import_manager.dart';
import 'package:fushi/src/models/file_export_manager.dart';
import 'package:fushi/src/models/local_audio_manager.dart';
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi/src/models/anki_integration.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart';
import 'package:fushi/src/sync/interconnect_post_transport.dart'
    show InterconnectPostTransport, kInterconnectConnectTimeout;
import 'package:fushi/src/sync/remote_dictionary_catalog_service.dart';
import 'package:fushi/src/sync/dictionary_transfer_service.dart';
import 'package:fushi/src/sync/interconnect_dictionary_lookup_section.dart'
    show applyInterconnectHostLookupIntent;
import 'package:fushi/src/sync/remote_audio_lookup_bytes.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show extractVideoCover;
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart'
    show
        FushiRemoteMiningTargetService,
        RemoteMineLanding,
        RemoteMiningTarget,
        kRemoteMiningKindAnki,
        kRemoteMiningKindReview;
import 'package:fushi/src/sync/host_remote_mining_targets.dart';
import 'package:fushi/src/anki/forwarded_mine_codec.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi/src/mining/bilibili_clip_miner.dart';
import 'package:fushi/src/mining/galgame_add_flow.dart'
    show adoptSourceScannedGames;
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi/src/mining/mining_image_mode_target.dart';
import 'package:fushi/src/mining/video_online_mining_mode.dart';
import 'package:fushi_engine/mining/sentence_audio_source.dart'
    show SentenceAudioSourcePick;
import 'package:fushi/src/media/video/video_pause_ocr_scope.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi/src/mining/immersion_capture_channel.dart';
import 'package:fushi/src/mining/youtube_clip_miner.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/module_registry.dart' show isAiModuleEnabled;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/settings/settings_schema.dart'
    show resetSettingsSchemaCache;
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi/src/sync/texthooker_ws_client_manager.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart'
    show RemotePopupDictionaryCss;
import 'package:fushi/src/onboarding/onboarding_sample_text.dart';
import 'package:fushi/src/sync/browser_extension_test_page.dart';
import 'package:fushi/src/sync/fushi_api_server.dart';
import 'package:fushi/src/sync/extension_profile_api.dart'
    show ExtensionProfileApi, ExtensionRequestServices;
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show isRemoteFetchNetworkFailure, kMiningAnimatedPlayOnceZoneKey;
import 'package:fushi/src/sync/fushi_api_server_manager.dart';
import 'package:fushi/src/sync/fushi_extension_api_core.dart';
import 'package:fushi/src/sync/extension_image_ocr_service.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/shortcut_preferences.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/platform/android/android_notification_channels.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/stats/stat_window.dart' show StatWindow;
import 'package:fushi/src/stats/study_goal_host.dart';
import 'package:fushi/src/stats/study_goal_period.dart';
import 'package:fushi/src/stats/study_goal_record.dart'
    show
        StudyGoal,
        StudyGoalReviewsHidden,
        StudyGoalSwipeScope,
        StudyGoalTodayLayout,
        studyGoalReviewsHiddenFor;
import 'package:fushi_engine/stats/study_goal_language.dart'
    show StudyGoalUnitChoice;
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/import/external_storage_access.dart';
import 'package:fushi/src/platform/host_platform.dart';
export 'package:fushi/src/stats/study_goal_period.dart' show StudyGoalPeriod;

export 'package:fushi/src/models/local_audio_manager.dart'
    show LocalAudioDbEntry, InvalidLocalAudioDbException;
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
final appProvider = ChangeNotifierProvider<AppModel>((ref) {
  return AppModel(ref.read(platformServicesProvider));
});

/// [sectionTabOrderAppFallback] 的应用实现：有 ProviderScope 且偏好已装载时读写
/// 偏好；没有 ProviderScope（启动早期 / 裸组件）或偏好未装载时返回 null。
SectionTabOrderStore? _appSectionTabOrderStore(BuildContext context) {
  final bool hasScope =
      context
          .getElementForInheritedWidgetOfExactType<
            UncontrolledProviderScope
          >() !=
      null;
  if (!hasScope) return null;
  final AppModel app = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appProvider);
  if (!app.isPreferencesReady) return null;
  return PrefsSectionTabOrderStore(app.prefsRepo);
}

/// App-wide second-screen controller (main engine). Starts itself once the
/// AppModel's preferences are loaded. Defined here rather than next to
/// [SecondScreenController] so that file stays out of the AppModel import
/// cycle (`test/build/import_cycle_guard_test.dart`): the controller only gets
/// preference callbacks injected.
final ChangeNotifierProvider<SecondScreenController>
secondScreenControllerProvider = ChangeNotifierProvider<SecondScreenController>(
  (Ref ref) {
    final AppModel appModel = ref.read(appProvider);
    final SecondScreenController controller = SecondScreenController(
      readPref: (String key) => appModel.prefsRepo.getPref(key),
      writePref: (String key, Object? value) =>
          appModel.prefsRepo.setPref(key, value),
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

/// Provides color for all quick actions.
final quickActionColorProvider = FutureProvider.autoDispose
    .family<Map<String, Color?>, DictionaryEntry>((ref, entry) async {
      AppModel appModel = ref.watch(appProvider);
      // Key each color to its action's uniqueKey in a single pass; a positional
      // colors[i] join would silently mismap if iteration order ever diverged.
      List<Future<MapEntry<String, Color?>>> futures = appModel
          .quickActions
          .values
          .map((e) async {
            return MapEntry(
              e.uniqueKey,
              await e.getIconColor(appModel: appModel, entry: entry),
            );
          })
          .toList();

      return Map<String, Color?>.fromEntries(await Future.wait(futures));
    });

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

/// 书架长按「悬浮字幕」启动后台听书的结果（供 UI 决定提示）。
enum BackgroundListenResult {
  /// 已启动后台听书会话。
  started,

  /// 该书没有可播放的有声书 / 字幕书（无记录或无音频文件）。
  noAudio,

  /// 找到了音频但加载失败。
  loadFailed,
}

/// 词典查询前的查询串清洗单一真相：换行折空格 → emoji 去除 → 首尾标点/符号剥离 →
/// 孤立代理项替换。此前 4 步 replaceAll 散在 [AppModel.searchDictionary] 内，无法单测
/// （依赖整页 AppModel + FFI）。纯逻辑（输入→输出确定）凿到这里，返回清洗后的查询串。
///
/// 替换契约逐字不变（变=查询语义/缓存键漂移）：`\n`→`' '`、[emojiRegex]→`' '`、
/// [punctuationRegex]→`''`、[loneSurrogateRegex]→`' '`，顺序固定。
@visibleForTesting
String normalizeSearchTerm(
  String searchTerm, {
  required RegExp emojiRegex,
  required RegExp punctuationRegex,
  required RegExp loneSurrogateRegex,
}) {
  // BUG-442：词典查询前先按同一码点上限截断（用 characters 不切碎代理对 / 字素簇）。
  // 防止超长串（如误把整章文本送进查词）让后续逐次 replaceAll 线性清洗卡顿，也与
  // 渲染层 / 排队层共用同一上限，单一真相。
  if (searchTerm.characters.length > kMaxLookupInputChars) {
    searchTerm = searchTerm.characters.take(kMaxLookupInputChars).toString();
  }
  searchTerm = searchTerm.replaceAll('\n', ' ');
  searchTerm = searchTerm.replaceAll(emojiRegex, ' ');
  searchTerm = searchTerm.replaceAll(punctuationRegex, '');
  searchTerm = searchTerm.replaceAll(loneSurrogateRegex, ' ');
  return searchTerm;
}

/// [normalizeSearchTerm] 在查词前用 [punctuationRegex]（`^[\p{P}\p{S}]+|[\p{P}\p{S}]+$`）
/// 剥掉查询串的**句首/句尾**标点/符号（『「"( 等），引擎才从剥离串的 0 位去屈折/前缀
/// 匹配，`bestLength` 也以剥离串为坐标系。返回原始串**句首**被剥掉的 UTF-16 code unit
/// 数（无句首标点=0）。剪贴板面板的句子横幅显示的是**原始**句子（含句首标点），整词
/// 高亮起点必须右移这段长度，否则高亮左移吞进句首括号、右缺词尾（BUG-773）。
///
/// 与 [normalizeSearchTerm] 共用同一 [punctuationRegex]（单一真相）：只取句首分支
/// （`match.start == 0` 的命中）；只有句尾标点时命中不在句首，返回 0。
///
/// 实现与正则住在 `lookup/lookup_edge_punctuation.dart`（取词层也要用），此处 re-export。

/// 词典搜索结果缓存键的单一真相，逐字不变（变=缓存击穿/旧条目命中不了）。格式：
/// `<term.length>:<term>/<maxTerms>/<maxResults>`。此前是 [AppModel.searchDictionary]
/// 内联插值，无法独立断言「键格式不漂移」。
///
/// [scanLength]：本次查词交给引擎的扫描窗口（[FushiDicts.scanLength]，反馈
/// ezCjUoU2QM）。同一个查询串在不同窗口下最长匹配不同，键必须带它；出厂值时后缀为空，
/// 键与此前逐字相同（[scanLengthCacheSuffix]）。
@visibleForTesting
String buildSearchCacheKey({
  required String term,
  required int maxTerms,
  required int maxResults,
  required int scanLength,
  bool chineseSimpToTrad = false,
}) {
  return '${term.length}:$term/$maxTerms/$maxResults'
      '${scanLengthCacheSuffix(scanLength)}'
      '${chineseSimpToTrad ? '/zh' : ''}';
}

/// 「按中文处理（引擎双向展开简体 ↔ 繁體拼写）」的唯一判据（反馈 3FY6vTqwV-）。
///
/// * 查词语言已知（[lookupLanguage] 非空：远端声明 / 媒体页登记 / 全局默认内容语言）→
///   只看它是不是中文。日语书里查「学生」不会因为装了中文词典就多出繁體变体。
/// * 查词语言未知 → 看启用的 term 词典里有没有声明为中文的
///   （[DictionaryLookupFilters.hasChineseTermDictionary]）。首页 / 查词页的独立查词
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
  required DictionaryLookupFilters filters,
}) {
  if (!enabled) return false;
  if (lookupLanguage != null && lookupLanguage.trim().isNotEmpty) {
    return isChineseLanguageTag(lookupLanguage);
  }
  return filters.hasChineseTermDictionary;
}

/// 把阅读器传来的原文振假名区间（以清洗前的 [raw] 为坐标系）对齐到 [normalizeSearchTerm]
/// 之后的 [normalized]：减去句首被剥掉的标点长度，丢掉越界 / 被截断 / 清洗后基字对不上
/// 的段（emoji 换空格等改变长度的清洗会让后续坐标失真，宁可不用也不错配）。
@visibleForTesting
List<FushiRubySpan> alignRubySpansToSearchTerm({
  required String raw,
  required String normalized,
  required List<FushiRubySpan> spans,
  required RegExp punctuationRegex,
}) {
  if (spans.isEmpty) return spans;
  final int lead = leadingPunctuationStripUnits(raw, punctuationRegex);
  return <FushiRubySpan>[
    for (final FushiRubySpan span in shiftRubySpans(
      spans,
      leadingStrip: lead,
      length: normalized.length,
    ))
      if (span.end + lead <= raw.length &&
          raw.substring(span.start + lead, span.end + lead) ==
              normalized.substring(span.start, span.end))
        span,
  ];
}

/// [AppModel.searchDictionary] 本机部分的结局。
class _LocalDictionaryLookup {
  const _LocalDictionaryLookup(DictionarySearchResult this.result)
    : isTerminal = false;

  /// 本机没有命中：调用方可以继续问远端。
  const _LocalDictionaryLookup.noMatch() : result = null, isTerminal = false;

  /// 引擎未就绪，或请求在后台关停时被作废：直接以空结果收尾，不再问远端。
  const _LocalDictionaryLookup.finalEmpty() : result = null, isTerminal = true;

  final DictionarySearchResult? result;
  final bool isTerminal;
}

/// 词典目录里装记录的文件，按优先级：导入写的 `blobs.bin`，没有时是存量升级把纯
/// freq / pitch / ipa 词典的记录重写进去的 `blobs3.bin`（升级提交后 `blobs.bin` 被删；
/// Windows 上删不掉时两份并存，内容是同一本词典，取哪份结论都一样）。
const List<String> kDictRecordFileNames = <String>['blobs.bin', 'blobs3.bin'];

/// [dictDir] 里现存的记录文件（见 [kDictRecordFileNames]），都没有时为 null。
/// 「记录文件是哪一个」只在这里判一次。
@visibleForTesting
File? dictRecordFileIn(String dictDir) {
  for (final String name in kDictRecordFileNames) {
    final File file = File(path.join(dictDir, name));
    if (file.existsSync()) return file;
  }
  return null;
}

/// 从记录文件（[dictRecordFileIn]）头部字节解码词典实际类型（freq/pitch），供 term
/// 词典的类型回填迁移。
/// 此前解析与 `RandomAccessFile` 的分次读/定位深交织（[AppModel._migrateDictionaryTypes]），
/// 无法单测（依赖真文件）。纯逻辑吃**已读入的字节**（调用方负责打开/读盘/关闭），按
/// 相同偏移解析，返回检测到的类型；非 freq/pitch 或头部不合法返回 `null`（调用方
/// `continue` 跳过该词典，保持 term 类型不动）。
///
/// 布局（与原 raf 逐次读逐字对齐）：
/// - `bytes[0]` 是记录类型，必须是 meta 记录：`0x01`（原样 JSON）或 `0x03`（预解析，
///   新导入 / 存量升级后的纯 freq / pitch / ipa 词典）。两者前缀相同（
///   `native/fushidicts/fushidicts_src/json/meta_record.hpp`），否则 `null`；
/// - `bytes[1] | (bytes[2] << 8)` 是 exprLen（小端 16 位）；
/// - modeLen 在偏移 `3 + exprLen` 处单字节，越界或 `0` 返回 `null`；
/// - mode 串是其后**至多** `modeLen` 字节（`String.fromCharCodes`）。原逻辑用
///   `raf.readSync(modeLen)`：文件到末尾时只返回剩余字节、不报错，故这里同样截断到
///   `bytes` 末尾（不因 modeLen 越界而提前返 `null`），逐字复刻原行为。
///   `'freq'`→frequency、`'pitch'`/`'ipa'`→pitch，其余 `null`。
@visibleForTesting
DictionaryType? decodeDictTypeFromBlobHeader(List<int> bytes) {
  if (bytes.length < 4) return null;
  if (bytes[0] != 0x01 && bytes[0] != 0x03) return null;

  final exprLen = bytes[1] | (bytes[2] << 8);
  final modeLenIndex = 3 + exprLen;
  if (modeLenIndex >= bytes.length) return null;
  final modeLen = bytes[modeLenIndex];
  if (modeLen == 0) return null;

  // 与原 raf.readSync(modeLen) 的截断语义一致：文件不足 modeLen 时取剩余字节。
  final modeStart = modeLenIndex + 1;
  final int modeEnd = (modeStart + modeLen) <= bytes.length
      ? (modeStart + modeLen)
      : bytes.length;
  final mode = String.fromCharCodes(bytes.sublist(modeStart, modeEnd));

  if (mode == 'freq') return DictionaryType.frequency;
  // 'ipa' 音标词典与 'pitch' 共用 pitch 存储/查询通道（native query_pitch 同时读
  // pitch + ipa meta 记录），故归入 pitch 桶，否则迁移期判不出类型、不会被注册成
  // pitch 词典，IPA 数据查不出来（TODO-687 块3）。
  if (mode == 'pitch' || mode == 'ipa') return DictionaryType.pitch;
  return null;
}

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
/// 的副本却会停在旧值（BUG-5609）。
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
        MusicAudioEffectsHost,
        MusicPluginQualityHost,
        AudioProductionHost,
        ExternalStorageAccess,
        LookupMatchSearchHost,
        StudyGoalHost,
        TrackingSeriesCardHost,
        RestorePointActionsHost,
        AiringCalendarHost {
  /// Platform-specific service implementations, injected at construction.
  final PlatformServices platformServices;

  AppModel(this.platformServices);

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
    _prefsRepo = prefsRepo;
    _databaseDirectory = databaseDirectory;
    // 初始化 late [_thumbnailsDirectory]：书架 / 视频卡渲染经 MediaSource
    // getOverrideThumbnailFilename 读它，未初始化会抛 LateInitializationError。测试里
    // 复用 databaseDirectory（存在且可写）即可，不读它的既有调用点不受影响。
    _thumbnailsDirectory = databaseDirectory;
    _localAudioManager = LocalAudioManager(
      prefsRepo: prefsRepo,
      databaseDirectory: databaseDirectory,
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
    final DatabaseSession session = _beginDatabaseSession(db, 'test');
    _ownDatabaseCloseQuiescers(session);
    if (dictionaryRepository != null) {
      _ownDictionaryRepository(session, () => dictionaryRepository);
    }
  }

  /// Test seam：当前这一代的生命周期（断言「某个资源确实登记在这一代上」用）。
  @visibleForTesting
  DatabaseSession? get databaseSessionForTesting => _session;

  /// Test seam：标成「初始化已完成」（只接了数据库的测试要验证关库信号把它置回 false 时用）。
  @visibleForTesting
  void markInitialisedForTesting() => _isInitialised = true;

  /// Test seam：注入词典资源目录（测试走真实的词典引擎排期路径时用，目录下按词典名建子目录）。
  @visibleForTesting
  void wireDictionaryResourceDirectoryForTesting(Directory directory) {
    _dictionaryResourceDirectory = directory;
  }

  /// Test seam：注入已 `loadFromDb` 的偏好仓库（只接了数据库的页面测试要读 / 改偏好时用）。
  @visibleForTesting
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) {
    _prefsRepo = prefsRepo;
  }

  /// Test seam：书库根目录（[appDirectory]；生产由 [initialise] 定）。
  @visibleForTesting
  void wireAppDirectoryForTesting(Directory directory) {
    _appDirectory = directory;
  }

  /// Test seam：像 [initialise] 那样把偏好仓库的变更转发成本模型的通知（首页等
  /// `ref.watch(appProvider)` 的页面靠它在偏好改动后重建）。只接了数据库 / 偏好的
  /// 页面测试要验证「别处改偏好 → 页面跟上」时调用。
  @visibleForTesting
  void forwardPreferenceChangesForTesting() =>
      prefsRepo.addListener(notifyListeners);

  /// Test seam：注入插件管理器（音乐页一初始化就读插件列表；只接了数据库、没有
  /// 数据目录的测试用它给一个临时目录下的空管理器）。
  @visibleForTesting
  void wireMusicPluginManagerForTesting(MusicPluginManager manager) {
    _musicPluginManager = manager;
  }

  /// Test seam：注入带假 Bangumi API 的 [MediaTrackingService]（控制通道 /
  /// 设置页测试不能打真网络）。与生产同一条路：登记在当前这一代上（先
  /// [wireDatabaseForTesting]），同一代里已有的先收掉。
  @visibleForTesting
  void wireMediaTrackingServiceForTesting(MediaTrackingService service) {
    _mediaTrackingServiceSlot.replace(_ownerScope, () => service);
  }

  /// 全应用共享的冲突弹窗调度器：三处同步入口（手动 / 关书后 / app 启动）
  /// 共用同一份会话级 snooze + 单飞状态，避免冲突弹窗互相重入或反复打扰。
  final SyncConflictPrompter syncConflictPrompter = SyncConflictPrompter();

  /// 删除传播的「其他设备已删除，本地也删？」确认弹窗调度器（同冲突弹窗纪律：会话级
  /// snooze + 单飞）。同步消费到远端删除标记后经 [presentDeletionCandidates] 弹出。
  final DeletionPromptPrompter syncDeletionPrompter = DeletionPromptPrompter();

  /// 7a 远程刮削：host 端需要一个刮削控制器代客户端搜候选 / 重刮。控制器归
  /// HomePage 持有并按偏好重建（它是唯一持 `VideoScrapeOperationGate` 的实例，
  /// host 不自造第二个协调器），HomePage 在 initState 登记、dispose 清除；未登记
  /// （弹窗词典 / 悬浮词典入口没有 HomePage）→ host 报「不支持远程刮削」。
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
  /// （[HostSubsystemArea.contentHashCache]）：不进数据根，就不会被「更改数据位置」
  /// 整树搬走，也不在备份的打包范围里；系统 / 用户清缓存只意味着下次重算。
  late final FileContentHashCache contentHashCache = FileContentHashCache(
    locateStore: () async => File(
      (await AppPaths.areaDirectory(
        kAppHostAreas[HostSubsystemArea.contentHashCache],
      )).path,
    ),
  );

  /// 手机字幕遥控器的播放器适配宿主：当前视频页登记 / 注销播放绑定，互联服务端
  /// 经 [syncServerController] 把它注入为 `videoRemoteControlV1` 能力。
  late final VideoRemoteHost videoRemoteHost = VideoRemoteHost(
    favorites: () => FavoriteSentenceRepository(database),
    favoriteChanges: () => FavoriteSentenceRepository(database).watchChanges(),
    // 点播：手机遥控从电脑视频库里选片、让电脑播放（不必先在电脑上开视频）。
    library: createVideoRemoteLibrary(
      database: () => database,
      navigatorKey: navigatorKey,
      stopAudiobook: () => audiobookSession.stop(),
      isMigrationReadonly: () => isMigrationReadonly,
    ),
  );

  /// 互联 host 的远程自更新实现（见 [createAppHostSelfUpdater]）。
  late final AppHostSelfUpdater hostSelfUpdater = createAppHostSelfUpdater(
    this,
  );

  /// App 级 Fushi LAN 同步服务端宿主：生命周期归 AppModel（整个会话），
  /// 不再绑在设置页 widget 上——否则切出「同步与备份」页就把服务端关了（BUG-085）。
  /// 启动时若用户启用了 host 则自动开，仅在用户关闭开关或退出 app 时停。配对批准
  /// 弹窗经全局 [navigatorKey]，故在任意界面都能弹。
  late final FushiSyncServerController
  syncServerController = FushiSyncServerController(
    navigatorKey: navigatorKey,
    database: () => database,
    syncDataDir: () => databaseDirectory.path,
    // TODO-1356: advertise this device's real per-platform name (hardware model
    // on mobile, hostname on desktop) so peers never see "localhost".
    deviceInfo: platformServices.deviceInfo,
    services: AppHostServices(
      remoteLookupServiceFactory: createRemoteLookupService,
      miningServiceFactory: HostProvided<FushiRemoteMiningService Function()>(
        createRemoteMiningService,
      ),
      videoRemoteServiceFactory: HostProvided<VideoRemoteService Function()>(
        () => videoRemoteHost,
      ),
      videoRemoteStopped: HostProvided<Future<void> Function()>(
        () => videoRemoteHost.releaseController(),
      ),
      historyServiceFactory: HostProvided<FushiRemoteHistoryService Function()>(
        createRemoteHistoryService,
      ),
      // 漫画 P3：互联 host 代跑 OCR（/api/ocr/* + capabilities.mangaOcr）。工厂来自
      // manga_ocr_provider（唯一引用 MangaOcrServiceImpl 的文件）；不支持内置 OCR 的
      // 平台（移动端）也接线——capability 会如实报 supported=false，client 据此隐藏。
      mangaOcrServiceFactory: HostProvided<MangaOcrService Function()>(
        () => createSelectedMangaOcrService(() => mangaOcrLocalModel),
      ),
      // 对端（手机）可在引擎下拉里点名本机的某个模型跑，不必跟着本机当前选择走。
      mangaOcrModelServicesFactory:
          HostProvided<Map<String, MangaOcrService> Function()>(
            createMangaOcrHostModelServices,
          ),
      // 通用任务（ASR 转录）/ 代下载 / 内容订阅：此前只有无头 fushi_server 接线，
      // app 当 host 时这三条端点 404，对端「下载到 <电脑>」的选项因此不出现。
      // 全部挂在本机既有的服务上（ASR 服务工厂与转录弹层同一份；下载管线 / 订阅
      // 服务 / registry 经 [appDownloadHost] 每次现取）。
      hostJobsFactory: HostProvided<Future<HostJobManager> Function()>(
        () async {
          final HostJobManager jobs = HostJobManager(
            jobRoot: Directory(
              EngineStorageArea.hostJobs.pathUnder(databaseDirectory.path),
            ),
            // 对端交来的有声书转录：本机有声书库里已有内容相同的音频就不必上传。
            inputMatcher: HostInputMatcher(
              candidates: () => hostAudiobookInputCandidates(database),
              cache: contentHashCache,
            ),
            runners: <HostJobRunner>[
              AsrHostJobRunner(
                serviceFactory: (AsrAudioProfile profile) =>
                    createAsrTranscriptionService(audioProfile: profile),
                resolveVideoPath: _resolveHostVideoPath,
              ),
              // 视频日语字幕管线（识别 + AI 校对 + 导出）：识别器挑选、AI 指派、作品
              // 上下文与专名表都与视频页面板同一份装配；管线缓存与面板共用同一个根，
              // 同一集从哪条入口跑都续同一份进度。
              VideoSubtitleHostJobRunner(
                resolveRecognizer:
                    (
                      VideoSubtitleSegmenterMode mode,
                      MossBackendPreference mossBackend,
                      VideoSubtitleLanguage language,
                    ) => resolveAppVideoSubtitleRecognizer(
                      mode: mode,
                      mossBackend: mossBackend,
                      language: language,
                    ),
                pipelineJobsRoot: videoSubtitleJobsRootUnder(
                  await AppPaths.supportRootDirectory(),
                ),
                database: () => database,
                resolveVideoPath: _resolveHostVideoPath,
                resolveDiscTitlePath: _resolveHostDiscTitlePath,
                aiSettings: () => prefsRepo,
                mossStatus: appMossProvisionStatus,
              ),
            ],
          );
          await jobs.load();
          return jobs;
        },
      ),
      downloadsFactory: HostProvided<HostDownloadHost Function()>(
        () => appDownloadHost,
      ),
      subscriptionsFactory: HostProvided<HostSubscriptionHost Function()>(
        () => appDownloadHost.subscriptions,
      ),
      // 把本机 BT 引擎借给已配对设备（对端「下载后端 = 互联设备」）。
      torrentEngineFactory: HostProvided<HostTorrentEngine Function()>(
        () => appPeerTorrentEngine,
      ),
      // AI 助手会话：手机经互联把「下载 xxx」交给本机，用本机的 AI 指派 / 资源
      // 搜索 / 下载管线办（装配与首页对话页入口同一份）；另有整场 AI 助手会话
      // （feature `agent`，工具集是本机的操作目录，记账与撤销落本机）。
      assistantFactory: HostProvided<HostAssistantProvider Function()>(
        () => createAppAssistantHost(this),
      ),
      // 互联共享音乐库（设计 2026-11-23，拍板 design-imusic-q2：与视频库 / 书库同级，跟着互联总开关走，
      // 不另设开关）：与无头服务端同一个引擎实现。
      musicLibraryFactory: HostProvided<EngineMusicLibraryHost Function()>(
        () => EngineMusicLibraryHost(
          database: () => isDatabaseReady ? database : null,
          // 网络来源（SFTP / WebDAV / AList）曲目由 host 用自己的来源解析器代读（design-imusic-q4），
          // 与本机播放同一个解析器（按来源缓存连接）。
          networkSource: (MusicTrackRow row) async {
            final MusicRemoteMediaResolver? resolver = musicRemoteMediaResolver;
            if (resolver == null) return null;
            final MusicRemoteStream? s = await resolver.resolve(
              MusicPlayItem(
                trackUid: row.trackUid,
                path: row.path,
                title: row.title,
                sourceId: row.sourceId,
              ),
            );
            return s == null
                ? null
                : (url: Uri.parse(s.url), headers: s.headers);
          },
          // 客户端请这台 host 重新匹配 / 绑定 MV（design-imusic-q9）：host 用自己的 MV 服务对自己的
          // 文件跑；在线搜索受这台 host 自己的 YouTube 合规门约束。
          videoMatcher: AppMusicHostVideoMatcher(
            () => MusicVideoService(database: database),
            online: () => isYoutubeMusicSourceAvailable,
          ),
        ),
      ),
      // 对端点名「给这个视频补字幕」：与刮削后自动补同一个服务（运行时随下载管线
      // 起停，每次现取）。
      videoSubtitleBackfill: HostProvided<VideoSubtitleBackfillRunner>(
        (String videoId, {String? language}) => backfillLibraryVideoSubtitle(
          database: database,
          service: _videoSubtitleBackfillService,
          videoId: videoId,
          confirmedIdentities: DownloadConfirmedIdentityResolver(database),
          language: language,
          seriesLanguage: _seriesSubtitleLanguage,
        ),
      ),
      // 引擎按请求实时读的 host 偏好（「允许为对端转码视频」）：给仓库本体而不是
      // 启动时的快照，用户改完设置不必重启互联服务。
      prefsStore: HostProvided<PrefStore Function()>(() => prefsRepo),
      // 「互联主机」AI 提供商：已配对设备把补全交给本机，用本机配的提供商执行。
      aiRelaySettings: HostProvided<AiSettingsSource Function()>(
        () => prefsRepo,
      ),
      // 已配对设备远程更新本机（反馈 Pp8XPyve0N）。同一个实例跨互联服务重启存活：
      // 在途下载的进度不因用户开关一次互联而丢。
      hostSelfUpdater: HostProvided<HostSelfUpdater Function()>(
        () => hostSelfUpdater,
      ),
      // 标记为「我的设备」的已配对设备跟随本机 Fushi 账户自动登录：对端只交来它自己的
      // 公钥，由本机账户代绑。
      // 排行榜服务是 Riverpod 单例（随 Profile 重建），经全局 navigatorKey 的容器现取。
      // 复习远程刷卡：已配对设备在本机复习上出卡 / 作答（复习模块关着时 SrsAppHost.current 为 null）。
      srsRemoteStore: HostProvided<SrsRemoteStoreService? Function()>(
        () => SrsAppHost.current?.remoteStore,
      ),
      // 已配对设备一轮复习同步跑完问本机加入了没有（BUG-4320）：与本机目录那一轮的闸门同一个判据
      // （srs_app_runtime.dart `firstSyncConfirmed`）。
      srsSync2Joined: HostProvided<bool Function()>(
        () => srsSync2MergeConfirmed,
      ),
      leaderboardLinkHost:
          HostProvided<InterconnectLeaderboardLinkHost Function()>(
            () => AppLeaderboardLinkHost(
              enabled: () => SyncRepository(
                database,
              ).isInterconnectLeaderboardLinkHostEnabled(),
              // 只认配对审批时选了「这是我的设备」/ 之后手动标记的 peer。
              isOwnerDevicePeer: (String token) =>
                  SyncRepository(database).isOwnerDevicePeerToken(token),
              service: () {
                final BuildContext? context = navigatorKey.currentContext;
                if (context == null) return null;
                return ProviderScope.containerOf(
                  context,
                  listen: false,
                ).read(leaderboardServiceProvider);
              },
            ),
          ),
      // 互联「来源共享」：服务器来源与插件包只发给本机主人标过「我的设备」的 peer。
      sourceShareHost: HostProvided<InterconnectSourceShareHost Function()>(
        () => AppInterconnectSourceShareHost(
          database: () => database,
          enabled: () =>
              SyncRepository(database).isInterconnectSourceShareHostEnabled(),
          isOwnerDevicePeer: (String token) =>
              SyncRepository(database).isOwnerDevicePeerToken(token),
          pluginStores: sourceSharePluginStoresOf,
        ),
      ),
      // 互联「插件中继」：替没有插件运行时的「我的设备」代跑本机插件。本机自己跑不了插件
      // （合规门 / 原生库）时不接线；开关与「我的设备」判据同来源共享，按请求现读。
      pluginRelayHost: HostProvided<InterconnectPluginRelayHost? Function()>(
        () => isMusicPluginSourcesAvailable
            ? AppMusicPluginRelayHost(
                manager: () => musicPluginManager,
                enabled: () => SyncRepository(
                  database,
                ).isInterconnectSourceShareHostEnabled(),
                isOwnerDevicePeer: (String token) =>
                    SyncRepository(database).isOwnerDevicePeerToken(token),
                httpClientFactory: createAppHttpClient,
                sharedItems: () => SyncRepository(
                  database,
                ).getInterconnectSourceShareHostItems(),
              )
            : null,
      ),
      libraryFactory: HostProvided<AppLibraryHost>(
        AppLibraryHost(
          // 宿主可以不给的那几样：全是请求到了才读库的闭包，不开库也能构造。钩子表
          // （`syncServerController.hostSlots` → docs/agent/server-parity-gaps.md）读的就是这一份，
          // 控制器 start 时原样交给下面的 build，库服务装的与表里列的不会两样。
          dependencies: LibraryHostDependencies(
            // 反馈 Jq1_ujHa4t：对端推来的 PDF 原件（服务器按内容嗅探后交给 `pdfBooks` 模块）。
            // 接了它本 host 才有这个模块、才在 capabilities 宣称 `liveLibrary.pdfBooks`，client 据此推 PDF。
            pdfBookImporter: HostProvided<LibraryPdfBookImporter>(
              (File pdfFile, String title) => PdfImporter.importFromPath(
                db: database,
                filePath: pdfFile.path,
                fileName: '$title.pdf',
                title: title,
              ),
            ),
            // 对端删书时 host 上 DB 行以外的东西：有声书 / 配对字幕书持久目录、override
            // 书名与封面（#3722 c37 审查遗留，同 BUG-4973）。
            bookDiskCleanup: HostProvided<LibraryBookDiskCleanup>(
              (EpubBookRow row, String? pairedSrtUid) =>
                  ReaderFushiSource.instance.cleanupBookFilesForHostDelete(
                    db: database,
                    appModel: this,
                    row: row,
                    pairedSrtUid: pairedSrtUid,
                  ),
            ),
            // 书架上的在线漫画没下载的章由本机运行时现取给对端（iPhone 没有在线源
            // 宿主，只能经互联读）。
            onlineMangaReader: HostProvided<OnlineMangaHostReader>(
              InterconnectOnlineMangaHostReader(onlineMangaLibraryService),
            ),
            // 在线源条目跨设备同步（拍板台 mY5VWg1nD-）：对端交来的清单并进本机库，
            // GET 时附上本机自己的清单。
            onlineLibraryParticipant: HostProvided<OnlineLibraryParticipant>(
              AppOnlineLibraryParticipant(() => database),
            ),
          ),
          build: (LibraryHostDependencies hostDependencies) => LocalLibraryHostService(
            database: () => database,
            dictionaryResourceRoot: dictionaryResourceDirectory,
            hostDependencies: hostDependencies,
            scrapeController: () async => videoScrapeControllerResolver?.call(),
            refreshDictionaryCache: () async {
              // host 侧（互联对端上传/删除词典）直接改 DB，Dart 侧内存 cache 不会自己
              // 跟上：不先 loadFromDb，_rebuildDictPathsCacheAsync 读的还是旧列表，刚被
              // 删掉的那本会被重新映射回引擎——幽灵词典，且它的目录再也删不掉
              // （BUG-1756）。
              await dictRepo.loadFromDb();
              await _rebuildDictPathsCacheAsync();
              dictRepo.clearDictionaryResultsCache();
            },
            runExclusive: runExclusiveWithSync,
            // BUG-2717：对端推来的聚合快照 / 合集清单只和「本地落库步骤」互斥，不排在
            // 本机整轮自动同步后面（整轮可能是几分钟的云备份，对端 15s 就超时）。本机
            // 出站同步的聚合 / 合集落库持的是同一把窄锁，见 sync_state_apply_lock.dart。
            runSyncStateExclusive: runExclusiveWithSyncStateApply,
            // BUG-714: 必须接线 importBookFromFile，否则 host 收到对端 client 的
            // PUT /api/library/books/<title> 时 importBook 抛 UnsupportedError，被
            // 服务端 catch 成 HTTP 500，互联/live 书籍推送（client→host）整体失效。
            // 生产实现即文档约定的 EpubImporter.importFromPath（tmp 文件名 = <title>.epub，
            // fileName 用作 epubPath 与标题回退）。
            //
            // 互联完整支持批次：先做漫画包内容嗅探（zip 根含 manga.json = 漫画书目录整
            // 树包），命中走 MangaImporter 的既有两遍式校验落库（防穿越/缺图/同名策略/
            // 回滚全部复用）；否则按 EPUB。端点与 tmp 命名不变，内容即真相。
            importBookFromFile: (File bookFile) async {
              if (await isMangaPackage(bookFile)) {
                // tmp 文件名 = <URL raw title>.epub（_serveAssetPackage 按端点 id 命名），
                // 去扩展名即身份标题。
                return importMangaPackageFile(
                  db: database,
                  file: bookFile,
                  title: path.basenameWithoutExtension(bookFile.path),
                );
              }
              return EpubImporter.importFromPath(
                db: database,
                filePath: bookFile.path,
                fileName: path.basename(bookFile.path),
              );
            },
            // BUG-2815：现读而非快照——host 服务只在互联启动时构造一次，快照会让之后
            // 新增 / 删除的本地音频库在对端清单与导出里都看不见。
            // BUG-3702：path 归一到本机落点，别的设备带来的库引用才能按本机文件导出。
            localAudioEntries: () => localAudioDbsOnThisDevice,
            localAudioStagingDir: temporaryDirectory,
            onLocalAudioImported: importSyncedLocalAudioDb,
            audioDatabaseRoot: Directory(
              EngineStorageArea.audiobooks.slashJoinedPathUnder(
                appDirectory.path,
              ),
            ),
            // 互联「配置文件」（Profile）双向搬运（用户诉求：把一台设备调好的配置搬到另一台）。
            // 三条依赖都注入回调而不是把 ProfileRepository 拖进 host service：它的构造还要
            // anki repo 与「词典装没装」的磁盘判据，那两样只有 AppModel 这里凑得齐。
            isProfileTransferEnabled: () =>
                SyncRepository(database).isInterconnectProfileTransferEnabled(),
            exportActiveProfileJson: () async {
              final ProfileRepository repo = interconnectProfileRepository();
              final int activeId = await repo.getActiveProfileId();
              if (activeId < 0) {
                // 没有激活 Profile（理论上 ensureDefaultProfile 之后不该出现）：如实报错，
                // 别回一份空 JSON 让对端导入出一个空配置。
                throw StateError('no active profile to export');
              }
              return repo.exportProfileToJson(
                activeId,
                // 与「配置管理」页导出同参：把指向本机 custom_fonts/ 的绝对路径剥成相对，
                // 免得对端拿到一堆指向不存在目录的字体路径。
                fontsRootDirectory: AppStorageArea.customFonts.pathUnder(
                  appDirectory.path,
                ),
              );
            },
            // 推送方随书带来的显示名：走 ReaderFushiSource（写穿 MediaSource 内存缓存，
            // 只写 DB 的话 host 书架会一直显示旧名直到重启）。
            adoptOverrideTitle:
                ({
                  required String bookKey,
                  required String title,
                  required int updatedAt,
                }) {
                  final ReaderFushiSource source = ReaderFushiSource.instance;
                  return source.adoptOverrideTitleIfNewer(
                    item: source.overrideTitleMediaItemForBookKey(bookKey),
                    title: title,
                    updatedAt: updatedAt,
                  );
                },
            importProfileJson: (String json) async {
              final ProfileRepository repo = interconnectProfileRepository();
              try {
                // 永远 createNew：入站配置不得覆盖本机任何既有 Profile，也不动当前激活的。
                final int id = await repo.importProfileFromJson(json);
                final ProfileRow? row = await repo.getProfileById(id);
                return row?.name ?? 'profile';
              } on ProfileImportException catch (e) {
                // wire 层只认 FormatException → 400（见 InterconnectProfileHost 的契约），
                // 不让 profile 层的异常类型漏进 sync 层。
                throw FormatException(e.toString());
              }
            },
            // 每个视频挑 sidecar 的目标语言由 host 按视频逐个解析（合集系列字幕语言 >
            // 字幕工作台默认语言 > 视频语言 > 刮削原语言 > 默认内容语言），不再全库固定日语。
            videoSubtitleExplicitLanguage: () => jimakuDefaultLanguage,
            videoDefaultContentLanguage: () => defaultContentLanguage,
            // client→host 视频上传（syncVideoFiles 开关驱动）：落 <documents>/remote_videos
            // （与 client 下载远端视频落点一致，AppPaths.remoteVideosDirectory 同目录）。
            videoCoversDirectory: VideoStorage.coversDir,
            uploadedVideoRoot: Directory(
              EngineStorageArea.remoteVideos.slashJoinedPathUnder(
                appDirectory.path,
              ),
            ),
            // 上传视频封面 best-effort 抽帧（桌面 ffmpeg；移动端无则留空占位）。
            videoCoverExtractor:
                ({required String videoPath, required String bookUid}) =>
                    extractVideoCover(videoPath: videoPath, bookUid: bookUid),
            // 对端「从所有设备删除」：只按内容身份删（HBK-AUDIT-022），不存在则幂等跳过。
            removeLocalAudioEntry: (String contentId) async {
              if (await removeLocalAudioByContentId(contentId) > 0) {
                notifyListeners();
              }
            },
          ).modules,
        ),
      ),
    ),
  );

  /// 自动同步（关书后 / app 启动）拿到报告后，若有冲突则弹解决对话框。
  /// fire-and-forget：present 是 barrier 对话框，不阻塞调用方；异常兜住并记日志，
  /// 不让它逃成未捕获 async error。签名与 [SyncReportCallback] typedef 完全一致，
  /// 故两处自动同步入口可直接传方法引用，无需再包 lambda。
  void presentAutoConflicts(SyncRunReport report, SyncBackend backend) {
    if (report.conflicts.isEmpty) return;
    syncConflictPrompter
        .present(
          navigatorKey: navigatorKey,
          db: database,
          backend: backend,
          conflicts: report.conflicts,
          source: ConflictSource.auto,
          inBook: isMediaOpen,
        )
        .catchError((Object e, StackTrace s) {
          debugPrint('[sync] auto conflict prompt failed: $e');
        });
  }

  /// 同步报告产出后的统一 UI 回调（onReport）：并列触发**冲突弹窗**与**删除传播确认
  /// 弹窗**。两者独立（无冲突时仍可能有删除候选，反之亦然），故不能嵌套在
  /// [presentAutoConflicts] 的 early-return 之内。签名与 [SyncReportCallback] 一致。
  void presentSyncPrompts(SyncRunReport report, SyncBackend backend) {
    presentAutoConflicts(report, backend);
    presentDeletionCandidates(report, backend);
  }

  /// 同步消费到「远端已删 ∧ 本地在库」候选后，弹逐条确认框让用户选是否本地也删。
  /// fire-and-forget（present 是 barrier 对话框，不阻塞）；解析 itemKey→展示标题后交
  /// [DeletionPromptPrompter]。删除应用与基线推进在 prompter 内完成。
  void presentDeletionCandidates(SyncRunReport report, SyncBackend backend) {
    if (report.deletionCandidates.isEmpty) return;
    _presentDeletionCandidatesAsync(report).catchError((
      Object e,
      StackTrace s,
    ) {
      debugPrint('[sync] deletion prompt failed: $e');
    });
  }

  Future<void> _presentDeletionCandidatesAsync(SyncRunReport report) async {
    final List<DeletionCandidateView> views = await _resolveDeletionViews(
      report.deletionCandidates,
    );
    if (views.isEmpty) return;
    await syncDeletionPrompter.present(
      navigatorKey: navigatorKey,
      db: database,
      views: views,
      highWaterMsByScope: report.deletionTombstonesHighWaterMsByScope,
      applyDeletions: _applyConfirmedDeletions,
      source: ConflictSource.auto,
      inBook: isMediaOpen,
    );
  }

  /// itemKey（bookKey/bookUid/displayName，用户看不懂）→ 展示标题（书名/视频名）。
  /// 查不到标题时退回 itemKey（绝不因缺标题吞掉候选）。
  Future<List<DeletionCandidateView>> _resolveDeletionViews(
    List<DeletionPropagationCandidate> candidates,
  ) async {
    final Map<String, String> bookTitles = <String, String>{
      for (final EpubBookMeta r in await database.getEpubBookMetas())
        r.bookKey: r.title,
    };
    final Map<String, String> videoTitles = <String, String>{
      for (final VideoBookRow r in await database.allVideoBooks())
        r.bookUid: r.title,
    };
    // 纯字幕书（standalone SRT）：itemKey 是 uid，展示其 title（TODO-2470 死角①）。
    final Map<String, String> srtTitles = <String, String>{
      for (final SrtBookRow r in await database.getAllSrtBooks())
        r.uid: r.title,
    };
    // 音乐曲目：itemKey 是内容派生的 track_uid，展示曲名。
    final Map<String, String> musicTitles = <String, String>{
      for (final MusicTrackRow r in await database.listMusicTracks())
        r.trackUid: r.title,
    };
    // 本地音频库：itemKey 是内容身份（HBK-AUDIT-022），展示本机这份库的显示名。
    final Map<String, String> localAudioTitles = <String, String>{};
    for (final LocalAudioDbEntry e in localAudioDbsOnThisDevice) {
      final String? id = await resolveLocalAudioContentId(e);
      if (id != null) localAudioTitles.putIfAbsent(id, () => e.displayName);
    }
    // 收藏句：itemKey 是内容键（用户看不懂），从本地在库收藏句解析回句子文本展示。
    // deleteLocal 候选必是本地仍在库者，映射通常命中；查不到退回 itemKey。
    final Map<String, String> favSentenceTexts = <String, String>{
      for (final FavoriteSentence s in await FavoriteSentenceRepository(
        database,
      ).getAll())
        FavoriteSentenceRepository.itemKeyOf(s): s.text,
    };
    return <DeletionCandidateView>[
      for (final DeletionPropagationCandidate c in candidates)
        DeletionCandidateView(
          candidate: c,
          // 命名统一 Phase 3.4：墓碑 mediaType 经 [SyncTombstoneKind.tryParse]
          // 显式解析（未知种类 → null → 原样展示 itemKey，透传语义不变）。
          title: switch (SyncTombstoneKind.tryParse(c.mediaType)) {
            // 有声书与其 epub 共享 bookKey，借书名；查不到退回 itemKey。
            SyncTombstoneKind.book ||
            SyncTombstoneKind.audiobook => bookTitles[c.itemKey] ?? c.itemKey,
            SyncTombstoneKind.video => videoTitles[c.itemKey] ?? c.itemKey,
            SyncTombstoneKind.srtbook => srtTitles[c.itemKey] ?? c.itemKey,
            // 收藏词：itemKey 是 NUL 连接键，展示其中的 expression（词本身）。
            SyncTombstoneKind.favoriteword =>
              parseFavoriteWordItemKey(c.itemKey)?.expression ?? c.itemKey,
            SyncTombstoneKind.favoritesentence =>
              favSentenceTexts[c.itemKey] ?? c.itemKey,
            SyncTombstoneKind.music => musicTitles[c.itemKey] ?? c.itemKey,
            // localaudio：itemKey 是内容身份，展示本机这份库的显示名。
            SyncTombstoneKind.localaudio =>
              localAudioTitles[c.itemKey] ?? c.itemKey,
            // null = 未知种类原样展示。浏览器历史 / 书签只经聚合快照传播、不进
            // 确认清单，到不了这里，兜底原样展示。
            SyncTombstoneKind.webhistory ||
            SyncTombstoneKind.webbookmark ||
            null => c.itemKey,
          },
        ),
    ];
  }

  /// 应用用户确认的删除：逐条按 mediaType 删本地（[DeleteScope.keepLocalOnly] /
  /// propagateDeletion:false——绝不回写墓碑造成传播循环）。删完刷新书架/视频列表。
  Future<void> _applyConfirmedDeletions(
    List<DeletionPropagationCandidate> confirmed,
  ) async {
    bool deletedVideoBook = false;
    // 书逐本不回收数据库空间，整批结束后回收一次（与视频同一纪律）。
    bool deletedBook = false;
    for (final DeletionPropagationCandidate c in confirmed) {
      try {
        // 命名统一 Phase 3.4：墓碑 mediaType 经 [SyncTombstoneKind.tryParse]
        // 显式解析后穷尽 switch（加种类时编译器强制补分支）；未知种类 → null
        // 分支，跳过但留痕（语义与旧 default 一致）。
        switch (SyncTombstoneKind.tryParse(c.mediaType)) {
          case SyncTombstoneKind.book:
            final DeleteBookResult result = await ReaderFushiSource.instance
                .deleteBook(
                  db: database,
                  bookKey: c.itemKey,
                  appModel: this,
                  scope: DeleteScope.keepLocalOnly,
                  compactDatabase: false,
                );
            deletedBook = deletedBook || result.deleted;
          case SyncTombstoneKind.video:
            final bool deleted = await VideoBookRepository(database)
                .deleteVideoBookAndReclaimAssets(
                  c.itemKey,
                  scope: DeleteScope.keepLocalOnly,
                  compactDatabase: false,
                );
            deletedVideoBook = deletedVideoBook || deleted;
          case SyncTombstoneKind.audiobook:
            await AudiobookRepository(
              database,
            ).deleteAudiobook(c.itemKey, propagateDeletion: false);
          case SyncTombstoneKind.srtbook:
            // 纯字幕书：itemKey = srt_books.uid。propagateDeletion 默认 false——
            // 消费远端删除标记时绝不回写墓碑，否则形成传播循环。
            await SrtBookRepository(database).delete(c.itemKey);
          case SyncTombstoneKind.localaudio:
            // 按内容身份找到本地音频源并移除（HBK-AUDIT-022；不回写墓碑：
            // keepLocalOnly 语义）。旧版本按显示名写的墓碑不是身份，不删。
            await removeLocalAudioByContentId(c.itemKey);
          case SyncTombstoneKind.favoriteword:
            // 解析 itemKey → 取消收藏。removeFavoriteWord 默认 propagateDeletion=true：
            // 本设备也需 favoriteword 墓碑抑制第三设备快照的并集复活（幂等，与源墓碑同键）。
            final parsed = parseFavoriteWordItemKey(c.itemKey);
            if (parsed != null) {
              await database.removeFavoriteWord(
                expression: parsed.expression,
                reading: parsed.reading,
                sourceType: parsed.sourceType,
              );
            }
          case SyncTombstoneKind.favoritesentence:
            // 按内容键取消收藏。默认写墓碑（本设备也需抑制第三设备并集复活，与源墓碑同键）。
            await FavoriteSentenceRepository(
              database,
            ).removeByItemKey(c.itemKey);
          case SyncTombstoneKind.webhistory:
          case SyncTombstoneKind.webbookmark:
            // v128 浏览器历史 / 书签的删除只经聚合快照仲裁落地，从不产生删除确认候选
            // （[SyncTombstoneKind.propagatesViaAggregateSnapshotOnly]）；万一出现也不在此删。
            debugPrint(
              '[sync] skip snapshot-only deletion ${c.mediaType}/${c.itemKey}',
            );
          case SyncTombstoneKind.music:
            // 音乐曲目：软删（与重扫发现文件消失同一语义），不回写墓碑。
            await database.softDeleteMusicTrack(
              c.itemKey,
              deletedAt: DateTime.now().millisecondsSinceEpoch,
            );
          case null:
            // 未知类型：跳过，但留痕——用户确认了删除、这里静默吞掉会造成
            // 「以为删了实际没删」且无从排查（mediaType 审计 2026-07-25）。
            debugPrint(
              '[sync] skip deletion of unknown mediaType ${c.mediaType}/${c.itemKey}',
            );
        }
      } catch (e) {
        debugPrint('[sync] apply deletion ${c.mediaType}/${c.itemKey}: $e');
      }
    }
    if (deletedBook) {
      await ReaderFushiSource.compactAfterBookDeleteBestEffort(database);
    }
    if (deletedVideoBook) {
      await VideoBookRepository(database).compactAfterVideoDeleteBestEffort();
    }
    // 删完刷新受影响的本地库缓存/书架（书 + 视频 + 有声书都可能变）。
    ReaderMediaType.instance.refreshTab();
    notifyListeners();
  }

  /// Refresh app-owned caches and visible home tabs after a sync run imports
  /// content into this device. Without this, pulled books/dictionaries/audio can
  /// be in Drift/on disk but stay invisible until a later rebuild or restart.
  Future<void> refreshAfterSyncRun(SyncRunReport report) async {
    if (!report.needsLocalLibraryRefresh) return;

    if (report.serviceConfigsImported > 0) {
      await refreshPrefCache();
      // 导入的服务配置不是「静态设置」，它们是 provider runtime 的构造入参：
      // Jimaku / OpenSubtitles / Torznab / TMDB 的 client 在
      // [prepareVideoDownloadProviders] 里按当时的 key 一次性建好，key 为空的
      // provider 干脆不进 registry。不重建 runtime，互联搬过来的字幕/索引器
      // 凭据要等到下次冷启动才生效（用户视角＝「同步了但还是搜不到字幕」）。
      await reloadVideoDownloadPipelineRuntime();
      // 追番令牌可能换人：设置页与首页的状态行监听 statusRevision，不 bump 就
      // 一直显示导入前的账号/未连接。
      _mediaTrackingService?.notifyStatusChanged();
    }

    // 来源共享收下的服务器来源同样落在偏好里（OPDS / AList / Kavita / OpenSubsonic 清单），
    // 读的是偏好缓存；插件管理器自己发变更事件，不需要这里管。
    if ((report.settingsImported > 0 || report.sourcesShared > 0) &&
        report.serviceConfigsImported == 0) {
      // 「同步设置」（AWp-0BtDDv）写进了别的设备的设置：偏好缓存、各媒体源设置、
      // 主题、快捷键都要从 DB 重读，否则要等下次冷启动才生效。
      await refreshPrefCache();
      notifyListeners();
    }

    if (report.dictionariesImported > 0) {
      // BUG-2752：同步导入直接写 dictionary_metadata，内存缓存不知道新词典；
      // 必须从 DB 整表重载再重建引擎。此前先 clearDictionariesCache() 再按
      // （已空的）缓存重建，引擎被装成空集合——本地词典全部「消失」直到重启。
      await reloadDictionariesFromDb();
      dictionaryMenuNotifier.notifyListeners();
    }

    if (report.booksImported > 0 ||
        report.booksRecovered > 0 ||
        report.audiobooksImported > 0 ||
        report.localBookProgressPulled > 0 ||
        report.collectionsUpdated > 0) {
      // 合集专属同步（仅 collectionsUpdated>0、无书内容导入）也必须刷新书架 tab：
      // 否则后台把合集成员落库后，书架非响应式的 _shelfMapsFuture 永不重载，合集
      // 不成组（书架合集不渲染，直到重启 app）。refreshTab 触发本 tab 的
      // tabRefreshNotifier，ReaderFushiHistoryPage 监听后重载合集折叠映射。
      ReaderMediaType.instance.refreshTab();
    }

    if (report.localAudioImported > 0) {
      DictionaryMediaType.instance.refreshTab();
    }

    notifyListeners();
  }

  /// Used for showing dialogs without needing to pass around a [BuildContext].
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
      throw StateError('database requested before any init path opened it');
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
  bool get isDatabaseReady => _session?.isOpen ?? false;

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
    return session;
  }

  /// [_openDatabaseSession] 的同步部分（测试 seam [wireDatabaseForTesting] 也走它）。
  DatabaseSession _beginDatabaseSession(FushiDatabase database, String label) {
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
    // 互联服务不随库换代重启。它从库派生、跨请求存活的状态（已配对凭据快照、设备名、合集清单缓存、
    // 导出包、流票……）按连接身份自己失效（engine 的 library_generation.dart），不靠这一声；这一声
    // 只让已配对设备列表按新库重拉。第一代没有可重拉的东西。
    if (previous != null) syncServerController.databaseGenerationChanged();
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

  /// 当前这一代（初始化路径上登记用）。没开过库时抛，与读 [_database] 同语义。
  DatabaseSession _requireSession() {
    final DatabaseSession? session = _session;
    if (session == null) {
      throw StateError('database session requested before any init path');
    }
    return session;
  }

  /// 偏好仓库变更转发成本模型通知：订阅的是这一代的仓库，本代关闭时撤。
  void _forwardPreferenceChanges(DatabaseSession session) {
    session.own<PreferencesRepository>(
      () => prefsRepo..addListener(notifyListeners),
      (PreferencesRepository r) => r.removeListener(notifyListeners),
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

  /// 媒体源共享的数据库引用：本代关闭时清掉（只清仍指向本代连接的那份）。
  void _attachMediaSourceDatabase(DatabaseSession session) {
    session.own<FushiDatabase>(
      () {
        final FushiDatabase database = session.database;
        MediaSource.setDatabase(database);
        return database;
      },
      MediaSource.clearDatabase,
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
    session.own<DictionaryRepository>(
      () {
        final DictionaryRepository repository = create();
        dictRepo = repository;
        _dictionaryRepoReady = true;
        return repository;
      },
      (DictionaryRepository repo) async {
        try {
          await repo.flushPendingWritesNow();
        } catch (e, stack) {
          ErrorLogService.instance.log(
            '${session.label}.dictionaryFlush',
            e,
            stack,
          );
        }
        if (_dictionaryRepoReady && identical(dictRepo, repo)) {
          _dictionaryRepoReady = false;
        }
        repo.dispose();
      },
      label: 'dictRepo',
    );
  }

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
    _srsStorageHostSlot.obtain(session, () {
      final FushiDatabase database = session.database;
      return SrsStorageHost(
        dbDirectory: _databaseDirectory.path,
        isMainProcess: isMainProcess,
        legacyDatabase: () => database,
        beforePrimaryOpen: beforePrimaryOpen,
      );
    });
  }

  /// 本进程复习笔记写入的执行方（BUG-5542，见 [SrsNoteWriter]）：只读打开复习库的 Android 辅助进程（`:popup` 查词窗 /
  /// 第二块屏面板）转交主进程执行，其余进程本地写。每次写入现选：装饰链可能先于本进程的初始化建好。
  late final SrsNoteWriter srsNoteWriter = SelectingSrsNoteWriter(
    _selectSrsNoteWriter,
  );

  SrsNoteWriter? _relaySrsNoteWriter;

  SrsNoteWriter _selectSrsNoteWriter() {
    final SrsStorageHost? host = _srsStorageHost;
    if (!Platform.isAndroid || host == null || host.isMainProcess) {
      return const LocalSrsNoteWriter();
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
      fallbackRolloverHour: () => statDayResetHour,
    );
  }

  /// 等 [initialise] / [initialiseForSrsWriteHost] 走完（主界面冷启动时转交的写入可能先到）；初始化失败时抛。
  Future<void> _awaitInitialisedForSrsRelay() async {
    if (_isInitialised) return;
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
    try {
      await _prepareRuntimeDirectories();
      await _openDatabaseSession(
        FushiDatabase(_databaseDirectory.path, isMainProcess: false),
        label: 'srsWriteHost',
        srs: (isMainProcess: true, beforePrimaryOpen: null),
      );
      _prefsRepo = PreferencesRepository(_database);
      await prefsRepo.loadFromDb();
      _applyStatDayResetHour();
      _isInitialised = true;
      notifyListeners();
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.srsWriteHostInit', e, stack);
      _initError = '$e';
      notifyListeners();
    }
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
  late ThemeNotifier themeNotifier;
  bool _themeListenerAdded = false;

  /// Preference management, extracted from AppModel for testability.
  PreferencesRepository? _prefsRepo;
  @override
  PreferencesRepository get prefsRepo => _prefsRepo!;

  @override
  bool get isPreferencesReady => _prefsRepo != null;

  /// v101 统一更新提醒。懒建：四个投递方（番剧订阅检查、漫画库刷新、扩展检查、
  /// app 版本检查）与更新页共用这一份，进程内单例。
  ///
  /// **不放 `initialise()`**：弹窗词典与悬浮词典是另外两个 entry point，不经
  /// `initialise()`，而它们也可能间接走到会投递的代码路径；懒 getter 让「谁用谁
  /// 建」，用不到的进程一分钱不花（与 `installAsrHostBindings` 那处同类教训）。
  ///
  /// 它握着这一代的连接与偏好仓库：随这一代丢弃，下一代按新连接懒建。
  late final OwnedSlot<UpdateFeedService> _updateFeedServiceSlot =
      OwnedSlot<UpdateFeedService>(
        'updateFeedService',
        (UpdateFeedService _) {},
      );
  UpdateFeedService get updateFeedService => _updateFeedServiceSlot.obtain(
    _ownerScope,
    () => UpdateFeedService(
      database: database,
      prefs: prefsRepo,
      notifier: systemNotifier,
      notificationText: localizedUpdateNotificationText,
    ),
  );

  /// 本进程唯一的系统通知后端（更新提醒与反馈回复提醒共用）。
  ///
  /// 必须只有一份：`flutter_local_notifications` 的插件是进程内单例，点击回调只有
  /// 一个槽位，谁最后 `initialize` 谁赢——两个消费方各建一份，先建的那方的通知点了
  /// 就没反应。所以点击统一进 [_onSystemNotificationResponse]，按载荷分派。
  /// 懒建，理由同 [updateFeedService]。
  UpdateNotifier? _systemNotifier;
  UpdateNotifier get systemNotifier =>
      _systemNotifier ??= LocalUpdateNotifier.isSupportedPlatform
      ? LocalUpdateNotifier(
          appName: 'Fushi',
          androidChannelName: t.notification_channel_updates,
          groupTitle: t.updates_notification_header,
          onResponse: _onSystemNotificationResponse,
        )
      : const NoopUpdateNotifier();

  /// 用户点了系统通知。先把窗口唤到前台——Windows 的 toast 激活只是回调进程，
  /// 不会替我们把主窗拉起来。连续收听提醒 → 到此为止。反馈回复通知 → 那条反馈的详情；其余是更新提醒：
  /// 本体 / 「打开」→ 那条更新的落点（番剧 = 播放该集）；「查看更新」/ 载荷解不出 /
  /// 条目已被清 → 更新中心。
  Future<void> _onSystemNotificationResponse(
    UpdateNotificationResponse response,
  ) async {
    await DesktopLookupService.instance.bringMainWindowToFront();
    // 连续收听提醒：唤到前台就是全部（提醒本身已经在通知里说完了）。
    if (response.payload == kListeningReminderNotificationPayload) return;
    final BuildContext? context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    final String? feedbackId = decodeFeedbackNotificationPayload(
      response.payload,
    );
    if (feedbackId != null) {
      await openFeedbackTicket(context, feedbackId);
      return;
    }
    if (!isDatabaseReady) return;
    final UpdateNotificationPayload? payload = UpdateNotificationPayload.decode(
      response.payload,
    );
    final UpdateFeedEntryRow? entry =
        payload == null || response.actionId == kUpdateNotificationActionViewAll
        ? null
        : await database.getUpdateFeedEntry(payload.entryId);
    if (!context.mounted) return;
    if (entry == null) {
      await openUpdatesCenter(context, updateFeedService);
      return;
    }
    // 与更新中心页同序：先标已读（「点开过」不取决于跳转成败），再跳。
    await updateFeedService.markSeen(<String>[entry.entryId]);
    if (!context.mounted) return;
    await openUpdateFeedEntry(context, entry);
  }

  /// 「打开落点」按钮的文案，按域。
  static String _openActionLabel(UpdateFeedKind kind) => switch (kind) {
    UpdateFeedKind.videoEpisode => t.updates_notification_open_video_episode,
    UpdateFeedKind.mangaChapter => t.updates_notification_open_manga_chapter,
    UpdateFeedKind.mangaExtension || UpdateFeedKind.animeExtension =>
      t.updates_notification_open_manga_extension,
    UpdateFeedKind.appRelease => t.updates_notification_open_app_release,
  };

  /// 通知文案的本地化外壳。服务层默认实现只组装结构（那一层要能在纯 Dart 单测里
  /// 跑，slang 的 `t` 需要 Flutter binding），这里补上句子与按钮。
  ///
  /// 正文 = 副标题 · 发布时刻（`MM-dd HH:mm`，本地化无关——toast 一行放不下
  /// 长格式，17 种语言一致）；多条时「第一条 等 N 项」。时刻只在**单条**时进正文：
  /// 汇总条的时刻属于谁说不清。
  static UpdateNotificationText localizedUpdateNotificationText(
    UpdateFeedKind kind,
    List<UpdateFeedDraft> fresh,
  ) {
    final UpdateFeedDraft first = fresh.first;
    final String openLabel = _openActionLabel(kind);
    final String viewAllLabel = t.updates_notification_view_all;
    if (fresh.length == 1) {
      final int? publishedAt = first.publishedAt;
      final String body = <String>[
        if (first.subtitle case final String subtitle when subtitle.isNotEmpty)
          subtitle,
        if (publishedAt != null)
          _shortMoment(DateTime.fromMillisecondsSinceEpoch(publishedAt)),
      ].join(' · ');
      return UpdateNotificationText(
        title: first.title,
        body: body,
        openLabel: openLabel,
        viewAllLabel: viewAllLabel,
      );
    }
    final String firstLine = first.subtitle == null || first.subtitle!.isEmpty
        ? first.title
        : '${first.title} · ${first.subtitle}';
    return UpdateNotificationText(
      title: first.title,
      body: t.updates_notification_summary(
        first: firstLine,
        count: fresh.length - 1,
      ),
      openLabel: openLabel,
      viewAllLabel: viewAllLabel,
    );
  }

  /// `MM-dd HH:mm`：[FushiTimeFormat.dayKey] 去掉年份 + [FushiTimeFormat.hourMinute]。
  static String _shortMoment(DateTime time) =>
      '${FushiTimeFormat.dayKey(time).substring(5)} '
      '${FushiTimeFormat.hourMinute(time)}';

  UpdateCheckScheduler? _updateCheckScheduler;
  UsageHeartbeat? _usageHeartbeat;

  /// 启动后台更新检查（漫画新章 + 漫画扩展）。幂等，重复调用不再起第二个定时器。
  ///
  /// **番剧不在这里**：订阅服务有自己的相位学习节奏。**app 版本也不在这里**：
  /// 启动期的 `UpdateChecker.scheduleCheck` 已经在查，那条链路顺手把结果投给更新
  /// 中心即可（见 home_page 的 onUpdateAvailable），再排一个定时器只会重复请求。
  ///
  /// 扩展两个 probe（漫画 / 视频）在「后台自动更新扩展」开着时，没建 manager 也会
  /// 为已装扩展建一个（见 [_mihonManagerForAutoUpdate]）；其余情况与下面同理。
  ///
  /// 漫画两个 probe 都**不主动拉起 Mihon runtime**：`mihonManager` 是懒建的，为了
  /// 后台检查而在启动时拉起一个 sidecar 进程，对没用过在线漫画的用户是纯亏。没起
  /// 来就这一轮跳过，等用户用过一次之后的检查自然会覆盖。
  void startUpdateChecks() {
    if (_updateCheckScheduler != null) return;
    final UpdateFeedService feed = updateFeedService;
    // 通知后端在这里（HomePage 已就绪、navigator 已存在）初始化：点击回调与
    // 冷启动回放都要有可跳转的 context。
    // 反馈回复提醒共用同一个通知后端：更新提醒的系统通知关着、反馈回复开着时，
    // 点击回调与冷启动回放也得挂上，否则点反馈通知拉起的 app 不会跳到那条反馈。
    unawaited(
      feed.warmUpNotifier(
        otherConsumers: feedbackReplyNotificationsEnabled(prefsRepo),
      ),
    );
    final UpdateCheckScheduler scheduler = UpdateCheckScheduler(
      prefs: prefsRepo,
      // 番剧新集域只看 `video_library_auto_update`，不看提醒开关（见
      // [updateCheckKindGate]）。
      isKindEnabled: updateCheckKindGate(
        videoLibraryAutoUpdate: () => prefsRepo.videoLibraryAutoUpdate,
        notifyEnabled: feed.isKindEnabled,
      ),
      // BUG-5387 审查遗留：后台更新探针都是后台写手（联网查新集 / 新章节并写库、
      // 投递更新中心），统一登记成当前库的后台工作——换库时关库等它们停稳，在途
      // 请求随关库中断。
      probes: _probesAsDatabaseWork(<UpdateFeedKind, UpdateProbe>{
        UpdateFeedKind.videoEpisode: () => runVideoLibraryUpdateProbe(
          database: database,
          feed: feed,
          loadMediaServers: SyncRepository(database).getMediaServers,
          // 不为后台检查拉起 Mihon 宿主（与漫画探针同理）；平台 / 合规门外
          // 恒为 null。
          animeManager: isVideoOnlineSourcesAvailable
              ? _animeMihonManager
              : null,
        ),
        UpdateFeedKind.mangaChapter: () async {
          if (_mihonManager == null) return;
          await runOnlineMangaUpdateProbe(
            database: database,
            serviceFor: onlineMangaLibraryService,
          );
        },
        UpdateFeedKind.mangaExtension: () => _runMihonExtensionProbe(
          feed,
          UpdateFeedKind.mangaExtension,
          MihonMediaKind.manga,
        ),
        UpdateFeedKind.animeExtension: () => _runMihonExtensionProbe(
          feed,
          UpdateFeedKind.animeExtension,
          MihonMediaKind.anime,
        ),
      }),
      // 自动更新开着时：扩展两个域在启动这一轮无视 24 小时间隔照查——自动安装
      // 只在「刚启动、还没碰过在线源」时做，被推迟的更新要在下次启动兑现。
      dueOnStart: mihonExtensionAutoUpdate
          ? const <UpdateFeedKind>{
              UpdateFeedKind.mangaExtension,
              UpdateFeedKind.animeExtension,
            }
          : const <UpdateFeedKind>{},
    );
    _updateCheckScheduler = scheduler;
    scheduler.start();
    // 自动备份与更新检查同一个时机起：首页已就绪，第一次到期检查挂在空闲任务上。
    autoBackup.start();
    registerAutoBackupController(autoBackup);
    // 安装统计心跳（iOS / 关了开关时它自己不发）：与更新检查同生命周期。
    final UsageHeartbeat heartbeat = UsageHeartbeat.forFushi(
      prefs: prefsRepo,
      executableVersion: packageInfo.version,
      channel: () => appUpdateChannelOf(this).name,
    );
    _usageHeartbeat = heartbeat;
    heartbeat.start();
  }

  /// 把每个更新探针包成「当前库的后台工作」（见 [FushiDatabase.runBackgroundWork]）。
  /// 每次跑探针时才取 [_database]：换过库后跑的探针登记在新库上。
  Map<UpdateFeedKind, UpdateProbe> _probesAsDatabaseWork(
    Map<UpdateFeedKind, UpdateProbe> probes,
  ) => <UpdateFeedKind, UpdateProbe>{
    for (final MapEntry<UpdateFeedKind, UpdateProbe> entry in probes.entries)
      entry.key: () => _database.runBackgroundWork<void>(
        'updates.${entry.key.name}',
        (DatabaseWorkToken _) => entry.value(),
      ),
  };

  Future<void> stopUpdateChecks() async {
    final UpdateCheckScheduler? scheduler = _updateCheckScheduler;
    final UsageHeartbeat? heartbeat = _usageHeartbeat;
    _updateCheckScheduler = null;
    _usageHeartbeat = null;
    autoBackup.stop();
    await scheduler?.stop();
    await heartbeat?.stop();
  }

  /// TODO-855: last prefs-version this process has reconciled its cache against.
  /// Used by [refreshPrefCacheIfChanged] so the warm-reuse :popup process only
  /// reloads its pref cache when the main app actually mutated a preference or
  /// switched profile, instead of unconditionally re-scanning the whole
  /// preferences table on every external lookup. -1 = not yet primed.
  int _lastSeenPrefsVersion = -1;

  /// Media history and search history, extracted for testability.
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

  /// Installed tracking plugins (docs/specs/2026-11-10-tracking-plugins.md):
  /// packages, storage and credentials under
  /// `<database dir>/tracking_plugins/`, not in Drift. Created by
  /// [_startTrackingPlugins] in the main process; null before that and where
  /// [isTrackingPluginsAvailable] is false.
  TrackingPluginManager? _trackingPluginManager;
  TrackingPluginManager? get trackingPluginManager => _trackingPluginManager;

  /// One provider per enabled plugin package (sign-in goes through these).
  PluginTrackingProviders? _trackingPluginProviders;
  PluginTrackingProviders? get trackingPluginProviders =>
      _trackingPluginProviders;

  /// Creates the plugin manager; the plugin list arriving (from
  /// [_installBundledTrackingPlugins]) and every later change re-apply the
  /// providers.
  void _startTrackingPlugins() {
    if (_trackingPluginManager != null) return;
    final TrackingPluginManager? manager = _createTrackingPluginManager();
    if (manager == null) return;
    _trackingPluginManager = manager;
    _trackingPluginProviders = PluginTrackingProviders(
      manager: manager,
      onAccountChanged: () => _mediaTrackingService?.notifyStatusChanged(),
    );
    manager.changes.addListener(_applyTrackingProviders);
  }

  /// Pins / installs the bundled plugins (Bangumi built in; AniList and
  /// MangaBaka included and removable), lists the plugins, then
  /// moves the built-in Bangumi token into the plugin
  /// ([startBundledTrackingPlugins]). The service was built without the
  /// built-in Bangumi on this path, so `bangumi` is served by the plugin as
  /// soon as it is registered and by nothing before. A moved token syncs at
  /// once.
  void _installBundledTrackingPlugins() {
    final TrackingPluginManager? manager = _trackingPluginManager;
    final PluginTrackingProviders? providers = _trackingPluginProviders;
    if (manager == null || providers == null) return;
    unawaited(
      startBundledTrackingPlugins(
        manager: manager,
        providers: providers,
        preferences: prefsRepo,
        removePref: prefsRepo.removePref,
        onError: (Object error, StackTrace stack) => ErrorLogService.instance
            .log('AppModel.startBundledTrackingPlugins', error, stack),
      ).then((BangumiTokenMigration result) {
        if (result == BangumiTokenMigration.moved) {
          unawaited(_mediaTrackingService?.syncNow());
        }
      }),
    );
  }

  TrackingPluginManager? _createTrackingPluginManager() {
    if (!isTrackingPluginsAvailable) return null;
    final String root = AppStorageArea.trackingPlugins.pathUnder(
      databaseDirectory.path,
    );
    return TrackingPluginManager(
      rootDir: Directory(root),
      engine: SharedTrackingPluginEngine.forApp(
        rootDir: root,
        httpClientFactory: createAppHttpClient,
        // Plugin logs are untrusted text: diagnostics only, never UI.
        log: (String id, String level, String message) =>
            debugPrint('[tracking-plugin] $id $level: $message'),
      ),
    );
  }

  /// The sites besides Bangumi: one per enabled tracking plugin.
  List<TrackingProvider> _trackingExtraProviders() =>
      _trackingPluginProviders?.current() ?? const <TrackingProvider>[];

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
      if (row == null || !isMediaServerVideoPath(row.videoPath)) continue;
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

  /// Dictionary metadata, history, and search caches.
  late DictionaryRepository dictRepo;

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
  /// [filters]：按哪份词典过滤快照判「有没有中文词典」；null = App 当前生效的词典
  /// （浏览器扩展所选非激活配置传它的 `lookupFilters`，与查词用的过滤同一份）。
  ///
  /// [requestedScriptVariants]：对端请求里带的**对端用户的开关**（`zhScriptVariants`），
  /// 非 null 时代替本机开关；null（本机查词 / 浏览器扩展 / 旧客户端）用 [prefs]（缺省
  /// 本机生效偏好）的开关。语言 / 词典判据一律在本机跑。
  bool lookupChineseSimpToTradFor(
    String? requested, {
    PreferencesRepository? prefs,
    DictionaryLookupFilters? filters,
    bool? requestedScriptVariants,
  }) {
    final DictionaryLookupFilters? effectiveFilters =
        filters ?? (_dictionaryRepoReady ? dictRepo.lookupFilters : null);
    return lookupUsesChineseScriptVariants(
      enabled:
          requestedScriptVariants ??
          (prefs ?? _prefsRepo)?.lookupChineseScriptVariants ??
          false,
      lookupLanguage: effectiveLookupLanguage(
        requested: requested,
        prefs: prefs,
      ),
      filters:
          effectiveFilters ??
          const DictionaryLookupFilters(
            hiddenDictionaryNames: <String>{},
            termDictionaryOrder: <String>[],
          ),
    );
  }

  /// 进入一个游戏时登记查词来源语言：[gameLanguage] 是游戏卡上声明的语言
  /// （`GalgameEntry.language`），未声明 / 不在库里落全局默认。hook 台词没有任何语言
  /// 声明可读，所以查词语言只能由本机按游戏条目决定——本机启动（库页 / 游戏首页）与
  /// host 开串流共用这一处；串流不接受接收端声明，也不沿用上一个媒体页留下的
  /// [currentLookupLanguage]。
  void enterGameLookupLanguage(String? gameLanguage) {
    currentLookupLanguage = resolveContentLanguage(
      explicit: gameLanguage,
      globalDefault: defaultContentLanguage,
    );
  }

  /// [dictRepo] 是否已经赋值。
  ///
  /// 它是 late 字段，而本代 [DatabaseSession] 在它被赋值**之前**就已打开，所以
  /// 「DB 已就绪」并不蕴含「词典仓库已就绪」——初始化早期与测试 seam 都能撞进这段
  /// 窗口，此时读 [dictionaries] 会抛 LateInitializationError。需要在初始化完成前
  /// 读词典（例如查词弹窗注入按词典语言分流的字体 CSS）的调用方必须先问这个。
  bool _dictionaryRepoReady = false;
  bool get isDictionaryRepoReady => _dictionaryRepoReady;

  /// Extracted sub-managers.
  late final AudioController audioCtrl = AudioController();

  /// Apple Music 账号与本平台的 MusicKit 桥（MusicKit 方案 §3.1 / §4）：播放后端与设置页共用。
  /// 懒建，进程级：账号持有桥订阅，网页桥还持有隐藏的 HeadlessInAppWebView（播放后端只
  /// 借用桥），模型销毁时只拆真正建过的那一份。
  AppleMusicAccount get appleMusicAccount => _appleMusicAccountSlot.obtain(
    _processLifetime,
    () => AppleMusicAccount(
      bridge: createAppleMusicBridge,
      connected: () => isPreferencesReady && prefsRepo.musicAppleMusicConnected,
      setConnected: (bool v) => prefsRepo.setMusicAppleMusicConnected(v),
    ),
  );
  late final OwnedSlot<AppleMusicAccount> _appleMusicAccountSlot =
      OwnedSlot<AppleMusicAccount>(
        'appleMusicAccount',
        (AppleMusicAccount account) => account.dispose(),
      );

  /// 播放器「喜欢」用的 Apple Music 评分客户端（懒建，跨账号复用：token 每次现取）。
  AppleMusicPersonalClient? _appleMusicRatingsClient;
  late final AnkiIntegration ankiIntegration = AnkiIntegration();

  /// 进程级常驻有声书会话（TODO-291 阶段2）：唯一持有 AudiobookPlayerController +
  /// 当前书元数据，常驻执行 cue→悬浮窗/媒体通知/位置落库同步，脱离 reader 页生命周期。
  /// reader 在场时经 [AudiobookSession.attachReader] 注册 WebView 侧回调。
  @override
  late final AudiobookSession audiobookSession =
      AudiobookSession(
          audioHandler: () => audioCtrl.audioHandler,
          showFloatingLyric: () => showFloatingLyric,
          showMediaNotification: () => showMediaNotification,
          floatingLyricStyle: _appLevelFloatingLyricStyle,
          floatingLyricVisibleLines: () => floatingLyricVisibleLines,
          audioJumpThresholdSec: () => audiobookJumpThresholdSec,
          floatingLyricClickLookup: () => floatingLyricClickLookup,
          onFloatingLyricLookup: (String text, int index, Rect? wordRect) {
            // app 级（无 reader attach）桌面悬浮窗点词：Windows 优先弹 867 app 外全局
            // 查词覆盖窗（TODO-872，主窗最小化/被遮挡也看得见）；覆盖窗不可用才回落
            // 常驻主窗口的 in-app 查词宿主 [FloatingLyricLookupHost]（main.dart 根
            // builder 挂载），不依赖进任何书（TODO-354 ①）。reader attach 时会换成
            // reader 的点词处理器。
            unawaited(() async {
              if (await tryFloatingLyricGlobalLookup(
                appModel: this,
                text: text,
                index: index,
                wordRect: wordRect,
              )) {
                return;
              }
              FloatingLyricLookupNotifier.instance.requestLookup(
                text,
                index,
                // 反馈 1Mwaro8UTC：与全局查词卡同口径（floating_lyric_lookup_routing），
                // 制卡例句取被点的这一整行。
                sentence: text,
              );
            }());
          },
          // 媒体会话与音乐 / 后台视频互斥（音乐模块 §7.5、拍板台 42UUu_kcwD-media）：
          // 会话归别人时，锁屏 / 耳机键不发给有声书。
          controlStreams: AudioControlStreams(
            playIntentStream: audioCtrl.streamFor(
              audioCtrl.playIntentStream,
              MediaSessionOwner.audiobook,
            ),
            seekStream: audioCtrl.streamFor(
              audioCtrl.seekStream,
              MediaSessionOwner.audiobook,
            ),
            skipNextStream: audioCtrl.streamFor(
              audioCtrl.skipNextStream,
              MediaSessionOwner.audiobook,
            ),
            skipPreviousStream: audioCtrl.streamFor(
              audioCtrl.skipPreviousStream,
              MediaSessionOwner.audiobook,
            ),
            toggleFloatingLyricStream: audioCtrl.toggleFloatingLyricStream,
          ),
          // BUG-2558：后台听书（reader 已 dispose）期间的学习统计写入方。两个 getter 都是
          // 闭包——本字段在 AppModel 字段初始化期构造，那时 database / 偏好都还没 ready。
          // 库没开时给 null（会话按「不记统计 / 不监听 cue 表」降级），不去碰 late 字段。
          database: () => isDatabaseReady ? database : null,
          studyIdleTimeout: () => readingIdleTimeout,
          // 与音乐 / 后台视频争同一个系统媒体会话：后开播的认领，被抢的暂停。
          mediaSeat: audioCtrl.seat(MediaSessionOwner.audiobook),
        )
        ..skipActionSeconds = (() =>
            ReaderFushiSource.instance.skipActionSeconds)
        ..onFloatingLyricClosePersist = (() => setShowFloatingLyric(false))
        ..floatingLyricWindowRect = _floatingLyricWindowRect
        ..onFloatingLyricBoundsPersist = _persistFloatingLyricWindowRect
        ..onToggleFloatingLyricFromNotification =
            toggleFloatingLyricFromControls;

  /// 进程级音乐会话（音乐模块，docs/specs/2026-10-23-music-module-design.md §7）：独立
  /// libmpv 实例（首次播放才建）、队列 / 无缝 / ReplayGain 编排，与有声书互斥持有
  /// 媒体会话。
  late final MusicSession musicSession = _createMusicSession();

  MusicLyricsLive? _musicLyricsLive;

  /// 音乐会话建好后才有（插件装卸时据此重拉收藏缓存，不为此去建会话）。
  MusicPluginFavorites? _musicFavorites;
  MusicStudyTracker? _musicStudy;

  /// 音乐会话 + 跟着引擎走的两个常驻伴随者（歌词当前行 → 桌面歌词 / 锁屏副标题；
  /// 学习统计写入面）。三者共用同一个引擎，所以在一处一起建。
  MusicSession _createMusicSession() {
    // 插件曲目在 mpv 后端打开时才取流：装配点先于任何播放装好（管理器仍按需懒建）。
    if (isMusicPluginSourcesUsable) {
      musicPluginPlaybackHost = MusicPluginPlaybackHost(
        manager: () => musicPluginManager,
        quality: (String path) => isPreferencesReady
            ? musicPluginQualityFor(path)
            : MusicPluginQuality.high,
      );
    }
    // 网络音乐来源（SFTP / WebDAV / AList）的曲目同样在打开时取流；解析器按来源缓存在
    // 这个进程级装配点里（交叉淡入的两个 mpv 实例共用一份连接）。
    musicRemoteMediaResolver ??= SourceMusicRemoteMediaResolver(() => database);
    // 曲库 / 本地歌单里的服务器曲目（v149）：起播 / 取封面的地址按当前服务器配置现算。
    musicServerBindingLoader ??= () => loadMusicServerBindings(this);
    // 互联共享音乐库（设计 2026-11-23）：已配对 host 的曲库按服务器接进来；host 曲目起播时才
    // 签票取流，封面经同一条钉扎通道取。
    final InterconnectMusicHosts musicHosts =
        InterconnectMusicHosts.instance ??= InterconnectMusicHosts(
          () => SyncRepository(database),
          // 与服务器曲库同一个「码率上限」设置：设了就请 host 转码（design-imusic-q6）。
          maxBitrateKbps: () => musicServerBitrateLimit(
            isPreferencesReady ? prefsRepo.musicServerMaxBitrate : 0,
          ),
        );
    musicFushiHostTrackOpener ??= musicHosts.openTrackPath;
    // 服务器曲目没随播放项带来的响度（音乐库 / 歌单还原的、Jellyfin 的专辑增益）起播时补查。
    // 服务器也没有时用客户端测的（离线副本的 sidecar / v176 测量列，见
    // music_server_loudness_measurer.dart）。
    musicServerLoudnessResolver ??= _musicServerLoudness;
    // 由专用后端播放的曲目（托管播放）；其余走默认链路（docs/specs/2026-10-31-apple-music-musickit.md
    // §3.3）。Apple Music 整曲：本平台有 MusicKit 播放器才装（Linux / macOS 13 没有，这类曲目
    // 落到 mpv 打不开、按单曲失败）。
    final List<MusicBackendRoute> backendRoutes = <MusicBackendRoute>[
      if (appleMusicAccount.platformSupported)
        appleMusicBackendRoute(() => appleMusicAccount.bridge!),
    ];
    final MusicPlayerEngine engine = MusicPlayerEngine(
      backendFactory: () => MusicRoutingBackend(
        routes: backendRoutes,
        // 交叉淡入（设计 §7.2）：关着时只有一个 mpv 实例、调用原样转发；开了在曲目真边界处
        // 用第二个实例预加载下一首、按样本等功率淡入淡出（music_crossfade.dart）。
        fallback: () => MusicCrossfadeBackend(
          instanceFactory: MpvMusicOutputBackend.new,
          platform: musicOutputPlatformOfHost(),
        ),
      ),
      capabilitiesOf: (MusicPlayItem item) =>
          musicBackendCapabilitiesFor(backendRoutes, item),
      gaplessEnabled: () => !isDatabaseReady || prefsRepo.musicGapless,
      replayGainEnabled: () => !isDatabaseReady || prefsRepo.musicReplayGain,
      baseSettings: _musicBaseOutputSettings,
    );
    final MusicSession session = MusicSession(
      engine: engine,
      audio: audioCtrl,
      hasSystemMediaSession: platformServices.hasSystemMediaSession,
      audiobook: audiobookSession,
      database: () => isDatabaseReady ? database : null,
      showMediaNotification: () => showMediaNotification,
      // NSFW 专辑的封面不进系统媒体控件 / 锁屏；偏好未就绪时按开关默认（开）处理。
      // 从 AppModel 自身派生：它转发当前偏好仓库的每次变化（换档案换仓库也跟得上），
      // 开关值真的变了才通知会话重发媒体卡（HBK-AUDIT-217）。
      watchNsfw: watchMediaNsfwSnapshot,
      blurNsfwCovers: DerivedValueListenable<bool>(
        this,
        () => !isPreferencesReady || prefsRepo.blurNsfwCovers,
      ),
      resumeMode: () => isPreferencesReady
          ? prefsRepo.musicResumeMode
          : MusicResumeMode.longTracks,
      // 歌曲收藏 = 平台账号的「喜欢」（插件 `like`）：首次被问到才拉喜欢集合。
      favorites: _musicFavorites = isMusicPluginSourcesUsable
          ? MusicPluginFavorites(
              MusicPluginManagerLikeHost(() => musicPluginManager),
              onError: (Object e, StackTrace st) =>
                  ErrorLogService.instance.log('MusicPluginFavorites', e, st),
            )
          : null,
      // Apple Music 整曲的「喜欢」= Apple Music 评分（要已连接账号）；iOS 上同样可用。
      appleMusicFavorites: AppleMusicFavorites(
        available: () =>
            isPreferencesReady &&
            prefsRepo.musicAppleMusicEnabled &&
            appleMusicAccount.canPlayFullTracks,
        client: () => _appleMusicRatingsClient ??= AppleMusicPersonalClient(
          credentials: appleMusicAccount.userCredentials,
          catalog: AppleMusicCatalogClient(
            tokens: appleMusicTokenSource,
            fullTracks: true,
          ),
        ),
        accountChanges: appleMusicAccount,
        onError: (Object e, StackTrace st) =>
            ErrorLogService.instance.log('AppleMusicFavorites', e, st),
      ),
    );
    // 桌面歌词点词查词遵守「查词时暂停」（与歌词页同一个设置）；关卡后续播。
    final MusicLookupPause lookupPause = MusicLookupPause(
      playback: engine,
      isPlaying: () => engine.isPlaying,
      play: engine.play,
      pause: engine.pause,
      settingEnabled: () => isDatabaseReady && prefsRepo.musicLyricsLookupPause,
    );
    GlobalLookupController.instance.addHiddenListener(lookupPause.lookupClosed);
    FloatingLyricLookupNotifier.instance.lookupClosed.addListener(
      lookupPause.lookupClosed,
    );
    // 制卡后「关闭弹窗、不续播」（拍板台 8ldy3d8XFA）：宿主关栈前先撤暂停标记。
    FloatingLyricLookupNotifier.instance.lookupPauseDropped.addListener(
      lookupPause.dropPauseMark,
    );
    final MusicLyricsLive live = MusicLyricsLive(
      engine: engine,
      service: musicLyrics,
      desktop: FloatingLyricMusicSurface(
        style: _appLevelFloatingLyricStyle,
        clickLookup: () => floatingLyricClickLookup,
        windowRect: _floatingLyricWindowRect,
        onBoundsChanged: (FloatingLyricWindowRect rect) =>
            unawaited(_persistFloatingLyricWindowRect(rect)),
        onLookup: (String text, int index, Rect? wordRect) {
          unawaited(() async {
            if (await tryFloatingLyricGlobalLookup(
              appModel: this,
              text: text,
              index: index,
              wordRect: wordRect,
            )) {
              // 全局查词卡确实弹出来了才暂停：关卡回调（onHidden）只对弹出过的卡触发。
              lookupPause.lookupStarted();
              return;
            }
            // requestLookup 对空白文本直接忽略、不会弹卡，也就不会有关卡回调来续播。
            if (text.trim().isEmpty) return;
            lookupPause.lookupStarted();
            FloatingLyricLookupNotifier.instance.requestLookup(
              text,
              index,
              // 反馈 1Mwaro8UTC：与全局查词卡同口径（floating_lyric_lookup_routing），
              // 制卡例句取被点的这一整行。
              sentence: text,
              hostModule: ModuleId.music,
            );
          }());
        },
        onPlayPause: () => unawaited(engine.togglePlayPause()),
        onPrevious: () => unawaited(engine.skipPrevious()),
        onNext: () => unawaited(engine.skipNext()),
        onClose: () => unawaited(setMusicDesktopLyrics(false)),
      ),
      desktopEnabled: () => isDatabaseReady && prefsRepo.musicDesktopLyrics,
      // 与有声书悬浮字幕同一个「同时显示句数」：自动 = 填满窗口（拖高看到更多行）。
      desktopSpan: () => floatingLyricVisibleSpan(
        isDatabaseReady
            ? prefsRepo.floatingLyricVisibleLines
            : PreferencesRepository.floatingLyricVisibleLinesDefault,
        autoFillsWindow: !Platform.isAndroid,
      ),
      mediaSessionEnabled: () =>
          isDatabaseReady && prefsRepo.musicLyricsMediaSession,
      sessionOwnerChanged: audioCtrl.sessionOwner,
      musicOwnsSession: () =>
          audioCtrl.sessionOwner.value == MediaSessionOwner.music,
      // 音乐让出窗口时，有声书若还挂着悬浮字幕就把它的窗口还回去。
      onDesktopReleased: () {
        if (audiobookSession.isActive && showFloatingLyric) {
          unawaited(
            audiobookSession.showFloatingLyricOverlay().then(
              (_) => audiobookSession.resyncFloatingLyricText(),
            ),
          );
        }
      },
    )..addListener(session.refreshMediaSession);
    session.mediaSessionLyricLine = () => live.mediaSessionLine;
    _musicLyricsLive = live;
    // 逐曲断点写穿：退出（桌面关窗 / ⌘Q / detach 都经 ExitFlushRegistry.flushAll）与进
    // 后台（Android 后台播放时进程随时可能被杀；AppLifecycleListener 不经 main.dart 里
    // Android 的早返回）。会话是进程级的，两处登记不注销。
    ExitFlushRegistry.instance.register(session.flushResumePoint);
    AppLifecycleListener(onPause: () => unawaited(session.flushResumePoint()));
    // 服务器曲目的播放上报（播放次数 / 最近播放回写到 Jellyfin / Subsonic）；退出时把正在
    // 播的这一首报停止。
    final MusicServerPlaybackReporter serverReporting =
        MusicServerPlaybackReporter(
          engine: engine,
          lookup: musicServerTracks.resolveItem,
          onTargetFailure: musicServerTracks.invalidate,
          onError: (Object e, StackTrace st) => ErrorLogService.instance.log(
            'MusicServerPlaybackReporter',
            e,
            st,
          ),
          isUnreachable: (Object e) => musicServerUnreachable(e),
          // 听够门槛却没送达（连不上 / 配置删了）的播放：记进离线补发队列。
          onUndelivered: (ref, int playedAtMs) => MusicServerOfflineQueue
              .instance
              .enqueuePlay(ref, playedAtMs: playedAtMs),
          // 那台服务器此刻连得通：顺带补发它积压的离线条目。
          onDelivered: (MusicServerBrowser b) =>
              unawaited(MusicServerOfflineQueue.instance.flushServer(b)),
        );
    session.serverReporting = serverReporting;
    // 服务器没给响度的服务器曲目：播过之后在后台测一次（与本地曲库同一个「自动测量」开关）。
    session.serverLoudnessMeasurer = MusicServerLoudnessMeasurer(
      database: () => isDatabaseReady ? database : null,
      serverLoudness: _musicServerLoudness.serverLoudness,
      enabled: () => isDatabaseReady && prefsRepo.musicLoudnessScan,
    );
    // 「正在播放」里服务器曲目的收藏。
    session.serverFavorites = MusicServerTrackFavorites(
      resolve: musicServerTracks.resolveItem,
    );
    // 下载离线副本时顺带把服务器歌词存进歌词缓存（离线照样有歌词）。
    musicServerDownloadLyricsSaver ??=
        ({
          required String trackUid,
          required int? durationMs,
          required MusicServerLyrics? lyrics,
        }) => musicLyrics.storeServerLyrics(
          trackUid: trackUid,
          durationMs: durationMs,
          lyrics: lyrics,
        );
    // 互联 host 曲目的离线副本：host 上生效的那份歌词（design-imusic-q12）。
    musicServerDownloadHostLyricsSaver ??=
        ({
          required String trackUid,
          required int? durationMs,
          required MusicHostLyrics? lyrics,
        }) => musicLyrics.storeHostLyrics(
          trackUid: trackUid,
          durationMs: durationMs,
          lyrics: lyrics,
        );
    ExitFlushRegistry.instance.register(serverReporting.flush);
    _musicStudy = MusicStudyTracker(
      engine: engine,
      database: () => isDatabaseReady ? database : null,
      listeningCountsAsStudy: () =>
          isDatabaseReady && prefsRepo.musicListeningCountsAsStudy,
      idleTimeout: () => readingIdleTimeout,
      lyricsFor: live.timelineFor,
      setLyricsWanted: live.setStudyWanted,
    );
    return session;
  }

  /// 歌词页之外的当前行（桌面歌词 / 锁屏副标题）。
  MusicLyricsLive get musicLyricsLive {
    musicSession;
    return _musicLyricsLive!;
  }

  /// 音乐学习统计写入面（决策 D4）。
  MusicStudyTracker get musicStudy {
    musicSession;
    return _musicStudy!;
  }

  bool get musicDesktopLyrics => prefsRepo.musicDesktopLyrics;
  Future<void> setMusicDesktopLyrics(bool value) async {
    await prefsRepo.setMusicDesktopLyrics(value);
    musicLyricsLive.onSettingsChanged();
  }

  bool get musicLyricsMediaSession => prefsRepo.musicLyricsMediaSession;
  Future<void> setMusicLyricsMediaSession(bool value) async {
    await prefsRepo.setMusicLyricsMediaSession(value);
    musicLyricsLive.onSettingsChanged();
    musicSession.refreshMediaSession();
  }

  MusicAssRenderPreference get musicKaraokeAssRender =>
      MusicAssRenderPreference.fromPref(prefsRepo.musicKaraokeAssRender);
  Future<void> setMusicKaraokeAssRender(MusicAssRenderPreference value) =>
      prefsRepo.setMusicKaraokeAssRender(value.prefValue);

  bool get musicListeningCountsAsStudy => prefsRepo.musicListeningCountsAsStudy;
  Future<void> setMusicListeningCountsAsStudy(bool value) async {
    await prefsRepo.setMusicListeningCountsAsStudy(value);
    musicStudy.onSettingChanged();
  }

  bool get musicGapless => prefsRepo.musicGapless;
  Future<void> setMusicGapless(bool value) async {
    await prefsRepo.setMusicGapless(value);
    await musicSession.engine.reapplySettings();
  }

  /// 逐曲断点续播模式（music_resume.dart）：只影响之后的打开，不打断当前曲。
  MusicResumeMode get musicResumeMode => prefsRepo.musicResumeMode;
  Future<void> setMusicResumeMode(MusicResumeMode value) async {
    await prefsRepo.setMusicResumeMode(value);
    notifyListeners();
  }

  bool get musicReplayGain => prefsRepo.musicReplayGain;
  Future<void> setMusicReplayGain(bool value) async {
    await prefsRepo.setMusicReplayGain(value);
    await musicSession.engine.reapplySettings();
  }

  /// 服务器曲目的响度补查：服务器的优先，服务器没有曲目增益时用客户端测的。
  late final BindingMusicServerLoudnessResolver _musicServerLoudness =
      BindingMusicServerLoudnessResolver(
        () => loadMusicServerBindings(this),
        measured: (ref) => musicServerMeasuredLoudness(
          ref,
          db: isDatabaseReady ? database : null,
        ),
      );

  /// 播放项 → 服务器曲目（播放上报、服务器歌词）：按当前配置的 Jellyfin / Subsonic 现建
  /// 客户端，缓存到认不出或上报失败为止。
  late final MusicServerTrackResolver musicServerTracks =
      MusicServerTrackResolver(
        () async => <MusicServerBrowser>[
          for (final MusicServerBinding b
              in (await (musicServerBindingLoader ??
                      () => loadMusicServerBindings(this))())
                  .values)
            b.browser,
        ],
      );

  /// 音乐歌词来源解析与落库（设计 §5.4）：sidecar → 内嵌 → 服务器歌词 / 插件自带 → LRCLIB。
  late final MusicLyricsService musicLyrics = MusicLyricsService(
    database: () => isDatabaseReady ? database : null,
    lrclib: LrclibClient(),
    // 互联 host 曲目：host 上生效的歌词为准，修改写回（design-imusic-q3）。
    hostLyrics: InterconnectMusicHostLyrics(
      () => InterconnectMusicHosts.instance,
    ),
    // 视频库字幕管线以前写在音频旁的 `<主名>.ja.srt`：有 asr 行时不当 sidecar。
    isGeneratedSidecar: (String audioPath, String path) async =>
        isDefaultVideoSubtitlePipelineOutput(
          jobsRoot: await defaultVideoSubtitleJobsRoot(),
          mediaPath: audioPath,
          path: path,
        ),
    onlineEnabled: () => isDatabaseReady && prefsRepo.musicLyricsOnline,
    serverLyrics: (String trackUid, String path) async {
      final MusicServerResolvedTrack? ref = await musicServerTracks.resolve(
        trackUid: trackUid,
        path: path,
      );
      final MusicServerBrowser? b = ref?.browser;
      if (ref == null || b is! MusicServerLyricsProvider) return null;
      return (
        lyrics: await (b as MusicServerLyricsProvider).lyricsFor(ref.trackId),
      );
    },
    pluginLyrics: isMusicPluginSourcesUsable
        ? (String pluginId, String trackId) =>
              musicPluginManager.source(pluginId).lyrics(trackId)
        : null,
    pluginSearch: isMusicPluginSourcesUsable
        ? (
            String pluginId,
            String title, {
            String? artist,
            String? album,
            int? durationMs,
            String? query,
          }) => musicPluginManager
              .source(pluginId)
              .lyricsSearch(
                title,
                artist: artist,
                album: album,
                durationMs: durationMs,
                query: query,
              )
        : null,
    pluginFetch: isMusicPluginSourcesUsable
        ? (String pluginId, Object ref) =>
              musicPluginManager.source(pluginId).lyricsFetch(ref)
        : null,
    providers: isMusicPluginSourcesUsable
        ? () async => enabledLyricsProviderIds(
            mergeLyricsSourceList(
              parseLyricsProviders(prefsRepo.musicLyricsProvidersRaw),
              <String>[
                for (final InstalledMusicPlugin p
                    in await musicPluginManager.list())
                  if (p.isLyricsSource) p.id,
              ],
            ),
          )
        : null,
  );

  /// 在线音源插件管理器（docs/specs/2026-10-28-music-plugins.md）：插件包与插件存储都在
  /// `<数据库目录>/music_plugins/`，不进 Drift。按首次访问懒建；没过
  /// [isMusicPluginSourcesAvailable] 的平台别来取。
  /// 本机此刻能装 / 能共享插件包的插件体系（互联「来源共享」用）：音乐插件看合规门与
  /// 原生库（iOS 没有，经互联中继用对端的插件）；追踪插件看管理器建没建（门同理）。
  List<SharedPluginStore> sourceSharePluginStoresOf() => <SharedPluginStore>[
    if (isMusicPluginSourcesAvailable)
      MusicSharedPluginStore(musicPluginManager),
    if (_trackingPluginManager case final TrackingPluginManager tracking)
      TrackingSharedPluginStore(tracking),
  ];

  MusicPluginManager? _musicPluginManager;
  MusicPluginManager get musicPluginManager =>
      _musicPluginManager ??= _createMusicPluginManager();

  /// 本机没有插件运行时时经互联用「我的设备」host 上的插件（[isMusicPluginRelayClient]）；
  /// 随管理器懒建，其余平台为 null。
  InterconnectMusicPluginRelay? _musicPluginRelay;

  /// 插件账号登录 / 退出后调：收藏（平台「喜欢」）缓存按新账号重拉。
  void onMusicPluginAccountChanged(String pluginId) {
    final MusicPluginFavorites? f = _musicFavorites;
    if (f != null && f.loaded) unawaited(f.refreshPlugin(pluginId));
  }

  MusicPluginManager _createMusicPluginManager() {
    final Directory pluginRoot = Directory(
      AppStorageArea.musicPlugins.pathUnder(databaseDirectory.path),
    );
    final MusicPluginManager manager = MusicPluginManager(
      rootDir: pluginRoot,
      // 非 Windows：保险库数据密钥在系统安全存储里（含旧版明文密钥文件的一次性迁移）。
      vaultKey: MusicPluginVaultKey(
        vaultRoot: pluginRoot.path,
        store: const FlutterMusicPluginSecretStore(),
      ).call,
      httpClientFactory: createAppHttpClient,
      // 插件日志是不可信文本：只进诊断日志，不进界面。
      log: (String id, String level, String message) =>
          debugPrint('[music-plugin] $id $level: $message'),
      // 插件中继（拍板台 wOMR4_Er7s 方案 b）：互联开着、「接收共享来源」开着时，问已配对
      // host 要它们愿意代跑的插件。
      relay: _musicPluginRelay = isMusicPluginRelayClient
          ? InterconnectMusicPluginRelay(
              transport: InterconnectMusicPluginRelayTransport(
                () => SyncRepository(database),
              ),
              enabled: () async {
                if (!isDatabaseReady) return false;
                final SyncRepository repo = SyncRepository(database);
                return await repo.isInterconnectEnabled() &&
                    await repo.isInterconnectSourceShareEnabled();
              },
            )
          : null,
    );
    // 装卸 / 启停插件：收藏缓存跟着重拉（还没被问到过的不拉，首次读时自己会拉）。
    manager.changes.listen((_) {
      final MusicPluginFavorites? f = _musicFavorites;
      if (f != null && f.loaded) unawaited(f.refresh());
    });
    return manager;
  }

  bool get musicLyricsOnline => prefsRepo.musicLyricsOnline;
  Future<void> setMusicLyricsOnline(bool value) =>
      prefsRepo.setMusicLyricsOnline(value);

  /// 音乐刮削（设计 §8）：MusicBrainz 主源 + AcoustID（有应用 key 才用）+ CAA + VGMdb（开关）。
  late final MusicScrapeService musicScrape = MusicScrapeService(
    database: () => isDatabaseReady ? database : null,
    acoustidApiKey: () => resolveMusicAcoustidApiKey(
      isDatabaseReady ? prefsRepo.musicAcoustidApiKey : '',
    ),
    vgmdbEnabled: () => isDatabaseReady && prefsRepo.musicVgmdbEnabled,
  );

  String get musicAcoustidApiKey => prefsRepo.musicAcoustidApiKey;
  Future<void> setMusicAcoustidApiKey(String value) =>
      prefsRepo.setMusicAcoustidApiKey(value);

  bool get musicVgmdbEnabled => prefsRepo.musicVgmdbEnabled;
  Future<void> setMusicVgmdbEnabled(bool value) =>
      prefsRepo.setMusicVgmdbEnabled(value);

  bool get musicLyricsLookupPause => prefsRepo.musicLyricsLookupPause;
  Future<void> setMusicLyricsLookupPause(bool value) =>
      prefsRepo.setMusicLyricsLookupPause(value);

  bool get musicLyricsBlurInactive => prefsRepo.musicLyricsBlurInactive;
  Future<void> setMusicLyricsBlurInactive(bool value) =>
      prefsRepo.setMusicLyricsBlurInactive(value);

  bool get musicLyricsShowTranslation => prefsRepo.musicLyricsShowTranslation;
  Future<void> setMusicLyricsShowTranslation(bool value) =>
      prefsRepo.setMusicLyricsShowTranslation(value);

  bool get musicLyricsShowRomanization => prefsRepo.musicLyricsShowRomanization;
  Future<void> setMusicLyricsShowRomanization(bool value) =>
      prefsRepo.setMusicLyricsShowRomanization(value);

  bool get musicLyricsShowRuby => prefsRepo.musicLyricsShowRuby;
  Future<void> setMusicLyricsShowRuby(bool value) =>
      prefsRepo.setMusicLyricsShowRuby(value);

  /// 本地 MV 后台自动匹配（音乐来源扫完后跑；「有 MV 时背景放 MV」关着不跑）。
  late final MusicVideoAutoMatcher musicVideoAutoMatch = MusicVideoAutoMatcher(
    database: () => isDatabaseReady ? database : null,
    enabled: () => isDatabaseReady && prefsRepo.musicLyricsMvBackdrop,
  );

  /// 后台响度扫描（缺 ReplayGain 标签的曲目，设计 §7.3）。
  late final MusicLoudnessScanner musicLoudness = MusicLoudnessScanner(
    database: () => isDatabaseReady ? database : null,
    enabled: () => isDatabaseReady && prefsRepo.musicLoudnessScan,
  );

  bool get musicLoudnessScan => prefsRepo.musicLoudnessScan;
  Future<void> setMusicLoudnessScan(bool value) async {
    await prefsRepo.setMusicLoudnessScan(value);
    if (value) unawaited(musicLoudness.schedule());
  }

  /// 音乐输出偏好（设计 §7.4）。库没开时给默认值（不碰 late 偏好）。
  MusicOutputSettings _musicBaseOutputSettings() {
    if (!isDatabaseReady) {
      return const MusicOutputSettings(
        gapless: true,
        replayGain: MusicReplayGainMode.off,
      );
    }
    return MusicOutputSettings(
      gapless: prefsRepo.musicGapless,
      replayGain: MusicReplayGainMode.off,
      replayGainPreampDb: prefsRepo.musicReplayGainPreampDb,
      exclusive: prefsRepo.musicExclusiveOutput,
      audioDevice: prefsRepo.musicAudioDevice,
      speed: prefsRepo.musicSpeed,
      volume: prefsRepo.musicVolume,
      dsdPcmRate: MusicDsdPcmRate.values.firstWhere(
        (MusicDsdPcmRate r) => r.hz == prefsRepo.musicDsdPcmRate,
        orElse: () => MusicDsdPcmRate.khz176,
      ),
      crossfade: Duration(milliseconds: prefsRepo.musicCrossfadeMs),
      crossfadeContinuous: prefsRepo.musicCrossfadeContinuous,
      effects: musicAudioEffects,
    );
  }

  @override
  Listenable get musicAudioEffectsChanges => prefsRepo;

  @override
  bool get musicAudioEffectsSupported =>
      musicSession.engine.capabilities.signalPath;

  /// 音效设置（偏好 → 值对象；库没开时为默认 = 关）。
  @override
  MusicAudioEffects get musicAudioEffects => isPreferencesReady
      ? readMusicAudioEffectsPrefs(prefsRepo)
      : const MusicAudioEffects();

  /// 当前显示的均衡预设（存的预设 + 当前增益，见 [MusicEqPreset.resolve]）。
  @override
  MusicEqPreset get musicEqPreset => isPreferencesReady
      ? readMusicEqPresetPref(prefsRepo)
      : MusicEqPreset.flat;

  /// 写音效设置（只写变了的偏好），然后重新下发到引擎。[preset] 给了就一并记下（选预设 /
  /// 手动拖推子落到自定义 / 复位回平直）。
  @override
  Future<void> setMusicAudioEffects(
    MusicAudioEffects next, {
    MusicEqPreset? preset,
  }) async {
    await writeMusicAudioEffectsPrefs(prefsRepo, next, preset: preset);
    await musicSession.engine.reapplySettings();
  }

  @override
  MusicPlayerEngine get musicPlayerEngine => musicSession.engine;

  /// 在线插件默认取流音质。没单独设过时沿用旧行为：由服务器码率上限反推。
  @override
  MusicPluginQuality get musicPluginQuality {
    final String? wire = prefsRepo.musicPluginQualityWire;
    return wire == null
        ? musicPluginQualityForBitrate(prefsRepo.musicServerMaxBitrate)
        : MusicPluginQuality.fromWire(wire);
  }

  /// 播放器里「只对这首」选的音质（插件占位路径 → 档位）。只活在本次进程里：它是一次性的
  /// 试听选择，不是设置；改默认档时一并清掉（默认档说了算）。
  final Map<String, MusicPluginQuality> _musicPluginQualityOverrides =
      <String, MusicPluginQuality>{};

  /// 这首插件曲目实际按哪一档取流。
  @override
  MusicPluginQuality musicPluginQualityFor(String path) =>
      _musicPluginQualityOverrides[path] ?? musicPluginQuality;

  /// 改默认音质；正在放的插件曲目按新档原位重取（进度、暂停态不变），当前曲不是插件曲目
  /// 而预排的下一首是时只重排下一首。非插件的远程曲目不受影响。
  @override
  Future<void> setMusicPluginQuality(MusicPluginQuality quality) async {
    _musicPluginQualityOverrides.clear();
    await prefsRepo.setMusicPluginQualityWire(quality.wire);
    await musicSession.engine.reopenCurrent(
      where: (MusicPlayItem item) => isMusicPluginPath(item.path),
    );
  }

  /// 只对 [path] 这首换档（不改默认）；它正在放就原位重取，是预排的下一首就重排下一首。
  @override
  Future<void> setMusicPluginQualityOverride(
    String path,
    MusicPluginQuality quality,
  ) async {
    if (quality == musicPluginQuality) {
      _musicPluginQualityOverrides.remove(path);
    } else {
      _musicPluginQualityOverrides[path] = quality;
    }
    notifyListeners();
    await musicSession.engine.reopenCurrent(
      where: (MusicPlayItem item) => item.path == path,
    );
  }

  double get musicReplayGainPreampDb => prefsRepo.musicReplayGainPreampDb;
  Future<void> setMusicReplayGainPreampDb(double value) async {
    await prefsRepo.setMusicReplayGainPreampDb(value);
    await musicSession.engine.reapplySettings();
  }

  bool get musicExclusiveOutput => prefsRepo.musicExclusiveOutput;
  Future<void> setMusicExclusiveOutput(bool value) async {
    await prefsRepo.setMusicExclusiveOutput(value);
    await musicSession.engine.reapplySettings();
  }

  String get musicAudioDevice => prefsRepo.musicAudioDevice;
  Future<void> setMusicAudioDevice(String value) async {
    await prefsRepo.setMusicAudioDevice(value);
    await musicSession.engine.reapplySettings();
  }

  double get musicVolume => prefsRepo.musicVolume;
  Future<void> setMusicVolume(double value) async {
    await prefsRepo.setMusicVolume(value);
    await musicSession.engine.reapplySettings();
  }

  double get musicSpeed => prefsRepo.musicSpeed;
  Future<void> setMusicSpeed(double value) async {
    await prefsRepo.setMusicSpeed(value);
    await musicSession.engine.reapplySettings();
  }

  int get musicDsdPcmRate => prefsRepo.musicDsdPcmRate;
  Future<void> setMusicDsdPcmRate(int value) async {
    await prefsRepo.setMusicDsdPcmRate(value);
    await musicSession.engine.reapplySettings();
  }

  int get musicCrossfadeMs => prefsRepo.musicCrossfadeMs;
  Future<void> setMusicCrossfadeMs(int value) async {
    await prefsRepo.setMusicCrossfadeMs(value);
    await musicSession.engine.reapplySettings();
  }

  bool get musicCrossfadeContinuous => prefsRepo.musicCrossfadeContinuous;
  Future<void> setMusicCrossfadeContinuous(bool value) async {
    await prefsRepo.setMusicCrossfadeContinuous(value);
    await musicSession.engine.reapplySettings();
  }

  late DictionaryImportManager _dictImportManager;

  /// BUG-1499 / BUG-1500：词典下载/更新任务的所有权持有者。挂在 [AppModel] 上而不是
  /// 词典页的 State 上，任务因此不随进度对话框的开关而生死——用户可以把进度框收起来
  /// 回去用 app，下载照跑；也因此它能成为「手动下载」与「启动静默自动更新」两条流程
  /// 的**唯一互斥点**（两条流程的导入共用同一个 `import_temp` 暂存目录，并发会互删）。
  ///
  /// BUG-2188：结果展示注入成 [_presentDictionaryOutcome]——带全文诊断的失败改走
  /// 「错误详情」框（可滚动、可选中、一键复制），不再只发一条被系统截成两行且不可
  /// 复制的原生 toast。
  late final DictionaryDownloadController dictionaryDownloadController =
      DictionaryDownloadController(showOutcome: _presentDictionaryOutcome);

  /// 词典任务结果的展示。有 `details` 且拿得到全局上下文时弹「错误详情」框，
  /// 否则退回 toast（启动早期 / 无 Navigator 时仍必须送达，不能静默丢弃）。
  void _presentDictionaryOutcome(DictionaryDownloadOutcome outcome) {
    final String? details = outcome.details;
    final BuildContext? context = _ctx;
    if (details != null && context != null) {
      unawaited(
        showErrorDetails(context, title: outcome.message, error: details),
      );
      return;
    }
    FushiToast.show(
      msg: outcome.message,
      severity: outcome.severity,
      toastLength: outcome.toastLength,
    );
  }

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
  LocalAudioManager? _localAudioManagerOrNull;
  LocalAudioManager get _localAudioManager => _localAudioManagerOrNull!;
  set _localAudioManager(LocalAudioManager value) =>
      _localAudioManagerOrNull = value;

  /// Android 原生 `TtsChannelHandler` 新挂上本引擎时重推本地音频库配置（BUG-3439，
  /// 见 [TtsChannel.onNativeHandlerAttached]）。管理器还没建好时什么也不做：
  /// `initialise()` 随后自己会绑定，那时原生 handler 已经在了。
  Future<void> rebindLocalAudioForNativeHandler() async {
    final LocalAudioManager? manager = _localAudioManagerOrNull;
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
  /// 按窗口尺寸档走默认（见 `adaptiveNavRailExtended`）。首页 rail 与桌面自绘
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
    focusNavigationEnabled: () => experimentalFocusNavigationEnabled,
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

  Color? get systemPrimaryColor => themeNotifier.systemPrimaryColor;

  Future<void> refreshSystemPalette() {
    if (!_themeListenerAdded) {
      return Future<void>.value();
    }
    return themeNotifier.refreshSystemPalette();
  }

  /// Used to get the versioning metadata of the app. See [initialise].
  PackageInfo get packageInfo => _packageInfo;
  late PackageInfo _packageInfo;

  /// Whether [initialise] has completed successfully.
  bool get isInitialised => _isInitialised;
  bool _isInitialised = false;

  /// 已迁移只读态（Fushi 迁移 P1-4，见 [kMigrationReadonlyPrefKey]）。
  /// 置位后本启动周期内：不自启互联/Yomitan 服务、不跑自动同步与后台写手。
  ///
  /// **包名门**：该偏好会随迁移 core 批原样合并进 Fushi 的库，只有真正运行为
  /// 老包（`app.hibiki.reader`）时才生效——否则 Fushi 导入完成后会误锁自己。
  /// 顺序有意：先查偏好（测试夹具里 [packageInfo] 是未初始化的 late 字段，
  /// 偏好为 false 时短路，不触发 LateInitializationError）。
  bool get isMigrationReadonly =>
      prefsRepo.getPref(kMigrationReadonlyPrefKey) == true &&
      packageInfo.packageName == kHibikiPackageName;

  /// BUG-815: the currently-running [_initialiseOnce] future, or null when no
  /// init is in flight. [initialise] uses it to serialise concurrent callers so
  /// a second init can never race the first over the shared [_database] /
  /// repositories / [_isInitialised]. Cleared when the in-flight run completes.
  Future<void>? _initInFlight;

  /// Non-null if [initialise] threw; UI should display this instead of spinning.
  String? get initError => _initError;

  /// Theme (with the system palette) and UI language are loaded: true from
  /// that point of [initialiseForDictionaryPopup] (before dictionaries and
  /// language engines), and whenever [isInitialised]. Secondary processes that
  /// paint before initialisation finishes wait for this instead of painting
  /// the seed-colour fallback first.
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
    try {
      await _closeDatabaseSession();
    } catch (e, stack) {
      // 关不干净时文件仍被占着：rollback 写日志前的可改名探测会报错、什么都不动。
      ErrorLogService.instance.log('AppModel.rollback.close', e, stack);
    }
    await store.rollback(plans);
  }

  /// 与设置页导出、控制通道导出同一份构造的备份服务：数据根下的书 / 有声书 / 字体 / 游戏封面树
  /// 一起打包，复习库经 [srsStorageForBackup]。
  BackupService createBackupService() => BackupService(
    db: database,
    dbDirectory: databaseDirectory.path,
    dictionaryResourceDirectory: dictionaryResourceDirectory.path,
    appVersion: packageInfo.version,
    booksRootDirectory: EngineStorageArea.epubBooks.pathUnder(
      appDirectory.path,
    ),
    audiobooksRootDirectory: EngineStorageArea.audiobooks.pathUnder(
      appDirectory.path,
    ),
    fontsRootDirectory: AppStorageArea.customFonts.pathUnder(appDirectory.path),
    gameCoversRootDirectory: AppStorageArea.gameCovers.pathUnder(
      appDirectory.path,
    ),
    srsStorage: srsStorageForBackup,
  );

  /// 自动备份（定时还原点 + 操作前还原点）。首页就绪后 [startUpdateChecks] 里启动调度，
  /// [stopUpdateChecks] 里停。
  @override
  late final AutoBackupController autoBackup = AutoBackupController(
    host: _AppAutoBackupHost(this),
  );

  /// 当前自动备份设置（设备本地偏好）。
  AutoBackupSettings get autoBackupSettings =>
      readAutoBackupSettings((String key) => prefsRepo.getPref(key));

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
        await _flushDictionaryWritesBeforeClose();
      } catch (e, stack) {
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

  /// Used to notify dictionary widgets to dictionary menu changes.
  final ChangeNotifier dictionaryMenuNotifier = ChangeNotifier();

  /// For refreshing on dictionary result additions.
  void refreshDictionaryHistory() {
    dictionaryMenuNotifier.notifyListeners();
  }

  static RegExp? _emojiRegexInstance;
  static RegExp get _emojiRegex =>
      _emojiRegexInstance ??= RegExp(RemoveEmoji().getRegexString());

  static final RegExp _punctuationRegex = lookupEdgePunctuationRegex;
  static final RegExp _loneSurrogateRegex = RegExp(
    '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:[^\uD800-\uDBFF]|^)[\uDC00-\uDFFF]',
  );

  /// 剪贴板面板句子横幅整词高亮定位（BUG-773）：查词前 [normalizeSearchTerm] 用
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
  bool get dataRootMigrationActive => _dataRootMigrationActive;

  /// 迁移进度（跨盘复制时 (已复制文件数, 总文件数)）。同盘 rename 瞬时完成不产生进度，
  /// 此时保持 null → UI 显示不确定进度条。
  ({int copied, int total})? _dataRootMigrationProgress;
  ({int copied, int total})? get dataRootMigrationProgress =>
      _dataRootMigrationProgress;

  /// TODO-1182：迁移失败原因文案。非 null 时根 widget 在迁移遮罩上改显「失败」态
  /// （原因 + 建议 + 重启按钮），而不是像旧实现那样立刻重启导致用户永远看不到失败。
  /// closeResources 已在搬移前关闭 DB（`_isInitialised=false`），本进程无法原地恢复，
  /// 故失败态不撤遮罩（撤了会落到裸 loading）；由用户在失败视图点「重启」回到干净旧根。
  String? _dataRootMigrationFailure;
  String? get dataRootMigrationFailure => _dataRootMigrationFailure;

  /// 失败态原因下面的建议（null = 不显示）。只有对这次失败真有用时才给：迁移已成功只是
  /// 重启失败、Android 固定目标、撞名这几种，通用的「换个空文件夹」建议是错的。
  String? _dataRootMigrationFailureHint;
  String? get dataRootMigrationFailureHint => _dataRootMigrationFailureHint;

  /// 进入迁移态：先于 [closeDatabase] 调用，确保「遮罩已上屏 → 关库 → 搬文件」的顺序，
  /// 这样根 widget 在 DB 关闭引发的 rebuild 里看到的是迁移遮罩而非裸 loading。
  void beginDataRootMigration() {
    _dataRootMigrationActive = true;
    _dataRootMigrationProgress = null;
    _dataRootMigrationFailure = null;
    _dataRootMigrationFailureHint = null;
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
    _dataRootMigrationActive = true;
    _dataRootMigrationProgress = null;
    _dataRootMigrationFailure = message;
    _dataRootMigrationFailureHint = hint;
    notifyListeners();
  }

  /// 退出迁移态。用户在失败视图点「重启」但重启不受支持时兜底回到（受限的）设置页。
  /// 成功路径会重启进程，不会执行到这里。
  void endDataRootMigration() {
    _dataRootMigrationActive = false;
    _dataRootMigrationProgress = null;
    _dataRootMigrationFailure = null;
    _dataRootMigrationFailureHint = null;
    notifyListeners();
  }

  /// TODO-1151：本地备份「导入/恢复」期间的全屏遮罩状态。导入同样会
  /// [closeDatabase]（释放数据库句柄以便整体替换 DB + 内容树），流程结束后必须
  /// 重启进程重新载入数据。旧实现只在设置行显示一个 24px 小圈、成功后延迟 500ms
  /// 直接 `exit(0)`，用户看到 app「突然消失」误以为失败。这里镜像 TODO-959 数据根
  /// 迁移的做法：进入导入态时把根 widget 切到明确的「正在导入备份，请勿关闭」遮罩，
  /// 完成后切到「导入完成 → 立即重启」确认视图，由用户点按（或后续可加倒计时）再退出。
  BackupImportPhase? _backupImportPhase;
  BackupImportPhase? get backupImportPhase => _backupImportPhase;
  bool get backupImportActive => _backupImportPhase != null;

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
  String? get backupImportMessage => _backupImportMessage;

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
  /// 锁按持有者凭据记：[beginBackupExport] 返回凭据，[endBackupExport] 只放自己的那把——以前是
  /// 一个布尔，先跑完的一方会把另一方正持有的锁放掉。
  Object? _backupExportOwner;
  @override
  bool get backupExportActive => _backupExportOwner != null;

  /// 打包阶段的确定进度（0..1）；null = 尚未进入打包。准备阶段（VACUUM INTO、按
  /// 分类裁剪行、枚举待打包文件）没有可分的量，UI 此时走不确定动画。与导入侧同理用
  /// [ValueNotifier]，让**只有进度条**随每个文件落盘重建，而不是整行重绘。
  final ValueNotifier<double?> backupExportProgress = ValueNotifier<double?>(
    null,
  );

  /// 拿导出锁：成功返回这次持有的凭据，已被别人持有返回 null（调用方按「已有备份在跑」处理）。
  Object? beginBackupExport() {
    if (_backupExportOwner != null) return null;
    final Object token = Object();
    _backupExportOwner = token;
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
    if (!identical(_backupExportOwner, token)) return;
    _backupExportOwner = null;
    backupExportProgress.value = null;
    notifyListeners();
  }

  /// 正在进行的「会关库 / 换库」流程数：备份导入（从校验到重启）、还原点替换 / 补回（含拍操作前
  /// 还原点）。持有期间自动备份不开跑（[autoBackupDatabaseAvailable]）。
  int _restoreFlows = 0;

  /// 开始一个会关库 / 换库的流程；返回的回调结束它（可重复调，只生效一次）。调用方必须先
  /// 在同一段同步代码里查过 [backupExportActive]：两者之间没有 await，就与自动备份的
  /// 「查库可用 + 拿锁」互斥。
  @override
  void Function() beginRestoreFlow() {
    _restoreFlows++;
    bool ended = false;
    return () {
      if (ended) return;
      ended = true;
      _restoreFlows--;
    };
  }

  /// 主库现在能不能拿来做定时备份：已初始化、没有导入 / 替换 / 补回 / 数据目录迁移在进行
  /// （遮罩没上、库没关）。
  bool get autoBackupDatabaseAvailable =>
      _isInitialised &&
      _backupImportPhase == null &&
      _restoreFlows == 0 &&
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
    _backupImportPhase = BackupImportPhase.running;
    _backupImportMessage = null;
    backupImportProgress.value = 0.0;
    notifyListeners();
  }

  /// 导入**成功**结束：切到确认视图（导入完成 → 立即重启），展示成功 [message]。
  /// DB 已关闭，必须重启才能重载数据。
  @override
  void completeBackupImport(String message) {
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

  /// 中文查词是否简体 ↔ 繁體双向互查（见 [PreferencesRepository.lookupChineseScriptVariants]）。
  /// 偏好未装好时按默认值（关）。
  bool get lookupChineseScriptVariants =>
      _prefsRepo?.lookupChineseScriptVariants ?? false;
  Future<void> setLookupChineseScriptVariants(bool value) =>
      prefsRepo.setLookupChineseScriptVariants(value);

  /// 查词结果顶部下拉是否清空查询（见 [PreferencesRepository.lookupPagePullToClear]）。
  /// 偏好还没装好（测试替身没跑 initialise）时按默认值，不抛——判据放在 getter
  /// 自己身上，读它的地方不各自判空。
  bool get lookupPagePullToClear => _prefsRepo?.lookupPagePullToClear ?? true;
  Future<void> setLookupPagePullToClear(bool value) =>
      prefsRepo.setLookupPagePullToClear(value);

  /// 进入查词页 / 清空查询时是否自动弹软键盘（见
  /// [PreferencesRepository.lookupPageAutoShowKeyboard]）。未初始化按默认值，同上。
  bool get lookupPageAutoShowKeyboard =>
      _prefsRepo?.lookupPageAutoShowKeyboard ?? true;
  Future<void> setLookupPageAutoShowKeyboard(bool value) =>
      prefsRepo.setLookupPageAutoShowKeyboard(value);

  /// 查词页按「返回上一级」（默认 Esc）是否最小化主窗（桌面；见
  /// [PreferencesRepository.lookupPageEscapeMinimizesWindow]）。
  bool get lookupPageEscapeMinimizesWindow =>
      prefsRepo.lookupPageEscapeMinimizesWindow;
  Future<void> setLookupPageEscapeMinimizesWindow(bool value) =>
      prefsRepo.setLookupPageEscapeMinimizesWindow(value);

  /// TODO-935 E0：应用数据根的唯一入口快照（启动期 [AppPaths.resolve] 解析一次）。
  /// [temporaryDirectory] / [appDirectory] / [databaseDirectory] 都从它派生，
  /// 后续 E1/E2/E3 换根只动 [AppPaths]，不必再碰这三个 getter 各自的调用点。
  AppPaths get appPaths => _appPaths;
  late AppPaths _appPaths;

  /// These directories are prepared at startup in order to reduce redundancy
  /// in actual runtime.
  /// Directory where data that may be dumped is stored.
  Directory get temporaryDirectory => _temporaryDirectory;
  late Directory _temporaryDirectory;

  /// Directory where data may be persisted.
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
  ProfileRepository interconnectProfileRepository() => ProfileRepository(
    database,
    platformServices.createAnkiRepository(),
    isDictionaryInstalled: isDictionaryInstalledOnDisk,
  );

  Directory get dictionaryResourceDirectory => _dictionaryResourceDirectory;
  late Directory _dictionaryResourceDirectory;

  /// Directory where browser cache data may be persisted.
  Directory get browserDirectory => _browserDirectory;
  late Directory _browserDirectory;

  /// Directory where media source thumbnails may be persisted.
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

  int get maximumSearchHistoryItems =>
      mediaHistoryRepo.maximumSearchHistoryItems;

  int get maximumMediaHistoryItems => mediaHistoryRepo.maximumMediaHistoryItems;

  /// Maximum number of dictionary history items.
  int get maximumDictionaryHistoryItems => lowMemoryMode ? 5 : 10;

  /// Maximum number of headwords in a returned dictionary result for
  /// performance purposes.
  final int defaultMaximumDictionaryTermsInResult = 10;

  String get stashKey => mediaHistoryRepo.stashKey;

  // ── dictionary delegates (DictionaryRepository) ────────────────────

  List<Dictionary> get dictionaries => dictRepo.dictionaries;

  /// 已装词典声明的词头语言（[Dictionary.effectiveSourceLanguage]，未声明为
  /// null）。系统语音兜底定语言用（`resolveSystemTtsLanguageTag` 第 3 级，
  /// BUG-3669）；词典仓库还没就位时为空。
  List<String?> get installedDictionarySourceLanguages => _dictionaryRepoReady
      ? <String?>[
          for (final Dictionary d in dictionaries) d.effectiveSourceLanguage,
        ]
      : const <String?>[];

  /// 名为 [dictionaryName] 的已装词典声明的词头语言；名字为空、没装这本或它没
  /// 声明时为 null。
  String? dictionarySourceLanguageOf(String? dictionaryName) {
    if (dictionaryName == null || dictionaryName.isEmpty) return null;
    if (!_dictionaryRepoReady) return null;
    for (final Dictionary d in dictionaries) {
      if (d.name == dictionaryName) return d.effectiveSourceLanguage;
    }
    return null;
  }

  /// 词典改名投影（真名 -> 显示名，只含改过名的）。推导在
  /// [dictionaryDisplayNameOverridesOf] 单点完成。
  ///
  /// 走 [dictionaries] 而不是直接读 `dictRepo`：那个 getter 是子类的覆盖点
  /// （测试替身靠它喂词典列表），绕过去就会在 `dictRepo` 这个 late 字段上炸
  /// LateInitializationError——实测过。
  Map<String, String> get dictionaryDisplayNameOverrides =>
      dictionaryDisplayNameOverridesOf(dictionaries);
  List<Dictionary> get termDictionaries => dictRepo.termDictionaries;
  List<Dictionary> get freqDictionaries => dictRepo.freqDictionaries;
  List<Dictionary> get pitchDictionaries => dictRepo.pitchDictionaries;
  List<Dictionary> get kanjiDictionaries => dictRepo.kanjiDictionaries;

  /// 词典管理「汉字」分区：纯 kanji 词典 + 混合词典的汉字部分，按分区顺序。
  List<Dictionary> get kanjiSectionDictionaries =>
      dictRepo.kanjiSectionDictionaries;

  /// 被用户在词典管理里关掉的词典名集合，查词结果生成与弹窗注入共用这一个真相源。
  ///
  /// 隐藏词典已不进 FFI 引擎（[bucketDictPaths]，BUG-3454），这份名单只是查询后
  /// 过滤的第二道保险：引擎重载是排期的，切换开关到下次装载之间引擎里仍是旧集合。
  /// 收口到这里是为了防漂移：之前这个表达式只在 `popup_settings_injection` 里有一份，
  /// 别的消费者（浏览器扩展的 HTTP 路径）拿不到它。
  ///
  /// 打开的作品带着作品级配置时按那份配置的视图（与本机查词同一份过滤，反馈 r9SgiayKxa）：
  /// 按激活配置给，作品配置开着、激活配置关着的词典查出来也会被弹窗滤掉。
  Set<String> get hiddenDictionaryNames {
    final ProfileSettingsView? workView = WorkProfileScope.instance.lookupView;
    if (workView != null) return workView.lookupFilters.hiddenDictionaryNames;
    return dictionaries
        .where((Dictionary d) => d.isHidden(JapaneseLanguage.instance))
        .map((Dictionary d) => d.name)
        .toSet();
  }

  /// 弹窗呈现（折叠 / 展开）该看的词典列表：打开的作品带着作品级配置时是那份配置的视图，
  /// 否则是激活配置（与 [hiddenDictionaryNames] 同一口径，反馈 r9SgiayKxa）。
  ///
  /// 词典仓库未就绪（启动早期、或 [_dictionaryRepoReady] 在重建期间置回 false）时返回空表：
  /// 浏览器扩展取主题（[browserExtensionThemeColors] → [_activePopupDisplayPrefs]）可能
  /// 在这段窗口里到达，不能去碰 late 的 [dictRepo]（BUG-4935 引入的依赖）。
  List<Dictionary> get lookupViewDictionaries =>
      WorkProfileScope.instance.lookupView?.dictionaries ??
      (_dictionaryRepoReady ? dictionaries : const <Dictionary>[]);

  bool _dictSourceBackfillStarted = false;

  /// 本进程已经探过类型的词典目录（探测结果的落库是 unawaited，写回之前
  /// [Dictionary.isTypeProbed] 还是 false，靠它防同一本被两条重建路径各探一遍）。
  final Set<String> _dictTypeProbeAttempted = <String>{};

  /// 启动期的词典类型自愈：把历史误分类的词典改回正确的桶。
  ///
  /// **每本词典一生只探一次**（[kDictTypeProbeKey] 标记，探测器版本变了才重探）。
  /// 这不是省几毫秒的优化，是本函数能不能在词典多的设备上跑完的问题：kanji 分支的
  /// [FushiDicts.probeDictContent] 会把整张 hash 表扫完、逐槽随机跳读 blobs.bin，
  /// 而纯 kanji 词典永远触发不了「term+kanji 都找到」的提前退出，扫的就是全表。
  /// 旧实现只在「需要改判」时才写标记，于是「探过、无需改判」和「没探过」在数据上
  /// 不可区分，纯 kanji 词典每次启动全表重扫一遍。这些扫描是同步 FFI，跑在 UI
  /// isolate 上，词典一多就把启动整个吞掉（用户报告：导入很多词典后 app 打不开）。
  ///
  /// 探测结果无论是否导致改判都会落库，所以第二次启动开始，这个循环对存量词典是
  /// 纯内存遍历、零 IO。
  ///
  /// BUG-4510：探测是主 isolate 上的同步读（`probeDictContent` / `blobs.bin`
  /// openSync+readSync），只对 [_dictResources] **已证明物化**的目录做——OneDrive
  /// 「按需文件」/ iCloud 驱逐成 dataless 的文件同步读会在内核里等云端回填，Timer
  /// 看门狗全失效。没证明物化的本次不探、不落标记，等物化探测证明之后的下一次重建
  /// 再探（两条重建路径都会调到这里）。
  void _migrateDictionaryTypes() {
    if (!_dictSourceBackfillStarted) {
      _dictSourceBackfillStarted = true;
      unawaited(_backfillDictionarySourceMetadata());
    }
    final dicts = dictRepo.dictionaries;
    for (final d in dicts) {
      // 探过就跳过——包括「探过、结论是什么都不用改」。
      if (d.isTypeProbed) continue;
      final String probeDir = path.join(
        dictionaryResourceDirectory.path,
        d.name,
      );
      if (_dictTypeProbeAttempted.contains(probeDir)) continue;
      if (!_dictResources.isReady(probeDir)) continue;

      // TODO-622 self-heal: a mixed JA-JA dictionary (term + embedded kanji
      // appendix) was misclassified as 'kanji' by the old detect_type, so its
      // 80k+ term entries only ever reached the kanji bucket and word lookup
      // returned nothing. Re-probe such dictionaries' on-disk blobs.bin via the
      // native single source of truth: if it actually contains term records,
      // demote it back to 'term' and tag metadata['hasKanji'] so the bucket
      // router also registers it as a kanji dict. A genuine KANJIDIC (kanji
      // records only, no term) keeps type 'kanji' and is left untouched.
      if (d.type == DictionaryType.kanji) {
        _dictTypeProbeAttempted.add(probeDir);
        // 目录不在（词典文件已被删/未落盘）时不落标记：这本压根没被探过，
        // 等文件回来再探。
        if (!Directory(probeDir).existsSync()) continue;
        // 探测放在下面的兜底之外：内容读不了它返回 0、不抛；能从这里抛出来的只有
        // 原生库加载失败（它不需要引擎句柄，可能是本进程第一个碰原生库的调用）。
        // 那是硬依赖缺失，不是「这一本改判失败」，照常抛给启动 / 重建路径。
        final int mask = FushiDicts.probeDictContent(probeDir);
        try {
          const int hasTerm = 0x1;
          const int hasKanji = 0x2;

          final bool mixed = mask & hasTerm != 0;
          // 纯 kanji 词典（mask 里没有 term）保持 kanji 类型不动，但**同样**要把
          // 标记写下去——这正是旧实现漏掉的那一半，也是每次启动全表重扫的来源。
          //
          // copyWith 而不是 new：构造器漏填的用户设置列会被
          // _dictionaryToCompanion 显式写成 NULL（不是 absent），这里只想换
          // type/metadata，逐字段重建会把用户手动指定的内容语言和改名一起抹掉。
          unawaited(
            dictRepo
                .updateDictionaryMetadata({
                  d.name: (current) {
                    final meta = Map<String, String>.of(current.metadata)
                      ..[kDictTypeProbeKey] = kDictTypeProbeVersion;
                    if (mixed && mask & hasKanji != 0) {
                      meta['hasKanji'] = 'true';
                    } else if (mixed) {
                      meta.remove('hasKanji');
                    }
                    return current.copyWith(
                      type: mixed ? DictionaryType.term : current.type,
                      metadata: meta,
                    );
                  },
                })
                .catchError((Object error, StackTrace stack) {
                  ErrorLogService.instance.log(
                    'AppModel.dictKanjiReclassify',
                    error,
                    stack,
                  );
                }),
          );
          if (mixed) {
            debugPrint(
              '[Fushi] reclassified kanji→term (mixed dict): ${d.name}',
            );
          }
        } catch (e, stack) {
          ErrorLogService.instance.log(
            'AppModel.dictKanjiReclassify',
            e,
            stack,
          );
          debugPrint('[Fushi] kanji reclassify error for ${d.name}: $e');
        }
        continue;
      }

      // freq/pitch 不需要探测（它们的类型来自导入时的 mode 串，没有历史误判形态），
      // 也就不落标记：这条分支不做任何 IO，重跑的代价是零。
      if (d.type != DictionaryType.term) continue;
      _dictTypeProbeAttempted.add(probeDir);

      final File? blobsFile = dictRecordFileIn(probeDir);
      if (blobsFile == null) continue;

      final raf = blobsFile.openSync();
      DictionaryType? detected;
      try {
        final int len = raf.lengthSync();
        if (len < 4) continue;
        // 读一个覆盖到 mode 串末尾的连续前缀（modeLen 单字节、上界 255，故 mode
        // 最长 255），把逐次 raf 读换成「读足够前缀 + 纯函数按相同偏移解析」。先读
        // 4 字节 header 拿 exprLen，再从头读到 modeEnd 上界，截断到文件长度。
        final header = raf.readSync(4);
        final exprLen = header[1] | (header[2] << 8);
        final int prefixLen = 3 + exprLen + 1 + 255;
        raf.setPositionSync(0);
        final List<int> head = raf.readSync(prefixLen < len ? prefixLen : len);
        detected = decodeDictTypeFromBlobHeader(head);
      } catch (e, stack) {
        ErrorLogService.instance.log('AppModel.dictTypeMigration', e, stack);
        debugPrint('[Fushi] dict type migration error for ${d.name}: $e');
        continue;
      } finally {
        raf.closeSync();
      }

      // 与 kanji 分支同理：探过就落标记，哪怕结论是「类型没错，不用改」。
      // 同上：copyWith 而不是逐字段 new（见 Dictionary.copyWith 的说明）。
      unawaited(
        dictRepo
            .updateDictionaryMetadata({
              d.name: (current) => current.copyWith(
                type: detected ?? current.type,
                metadata: <String, String>{
                  ...current.metadata,
                  kDictTypeProbeKey: kDictTypeProbeVersion,
                },
              ),
            })
            .catchError((Object error, StackTrace stack) {
              ErrorLogService.instance.log(
                'AppModel.dictTypeMigration',
                error,
                stack,
              );
            }),
      );
      if (detected != null) {
        debugPrint('[Fushi] migrated dict type: ${d.name} → ${detected.name}');
      }
    }
  }

  /// 启动期一次性：给在线更新功能之前导入的词典从磁盘 index.json 补来源字段
  /// （revision / isUpdatable / indexUrl / downloadUrl），见 [kDictSourceProbeKey]。
  /// 没有这一步，这些词典的「更新」按钮只能让用户自己去下新包再选文件，
  /// 「更新全部词典」也会漏掉它们。
  ///
  /// 异步读盘（不在 UI isolate 上同步 IO，OneDrive「仅云端」目录会同步卡死），
  /// 全部读完后一次批量落库（只重载一次引擎）。落库前按名字取**当前**缓存里的
  /// 那本再合并，不拿开头的快照覆盖读盘期间别处写下的变更（比如类型自愈标记）。
  Future<void> _backfillDictionarySourceMetadata() async {
    final Map<String, Map<String, String>> fromIndex =
        <String, Map<String, String>>{};
    for (final Dictionary d in dictRepo.dictionaries) {
      if (!needsSourceMetadataBackfill(d.metadata)) continue;
      final File indexFile = File(
        path.join(dictionaryResourceDirectory.path, d.name, 'index.json'),
      );
      try {
        // 文件不在不打标记：可能只是还没落盘，下次启动再读。
        if (!await indexFile.exists()) continue;
        fromIndex[d.name] = parseSourceMetadataFromIndexJson(
          await indexFile.readAsString(),
        );
      } catch (e, stack) {
        ErrorLogService.instance.log('AppModel.dictSourceBackfill', e, stack);
      }
    }
    if (fromIndex.isEmpty) return;
    // 调用方是 unawaited：落库失败不能漏成未捕获的 zone 错误。不打标记即下次
    // 启动再试。
    try {
      await dictRepo.updateDictionaryMetadata({
        for (final entry in fromIndex.entries)
          entry.key: (current) => needsSourceMetadataBackfill(current.metadata)
              ? current.copyWith(
                  metadata: mergeBackfilledSourceMetadata(
                    current.metadata,
                    entry.value,
                  ),
                )
              : null,
      });
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.dictSourceBackfill', e, stack);
    }
  }

  /// 引擎装载用的开关状态（与 [live] 逐一对应）：激活配置 ∪ 当前作品会话视图，两条装载
  /// 路径共用（[DictionaryRepository.engineLoadStatesOf]，反馈 r9SgiayKxa）。
  List<({bool hidden, Map<String, String> metadata})> _engineLoadStates(
    List<Dictionary> live,
  ) => DictionaryRepository.engineLoadStatesOf(
    live,
    WorkProfileScope.instance.lookupView?.dictionaries,
  );

  // 隐藏的词典（四种类型）一律不进引擎（BUG-177/TODO-094/BUG-3454）；「隐藏」= 激活配置与
  // 当前作品会话视图都关着（[_engineLoadStates]）。always rebuild 即使全空：删掉最后一本要落进空引擎让
  // 旧 in-memory 索引失效，查询不再命中（BUG-171）。分桶 switch 收口在 [bucketDictPaths]。
  void _rebuildDictPathsCache() {
    _migrateDictionaryTypes();
    final List<Dictionary> dictList = dictRepo.dictionaries;
    final states = _engineLoadStates(dictList);
    final List<DictPathEntry> entries = <DictPathEntry>[];
    for (var i = 0; i < dictList.length; i++) {
      final Dictionary d = dictList[i];
      final p = path.join(dictionaryResourceDirectory.path, d.name);
      entries.add(
        dictPathEntryOf(
          type: d.type,
          path: p,
          exists: Directory(p).existsSync() && _dictResources.isLoadable(p),
          hidden: states[i].hidden,
          metadata: states[i].metadata,
          order: d.order,
          languageOverride: d.languageOverride,
        ),
      );
    }
    _recheckDictionaryFileHealthSync(dictList, states);
    // 排期而不是就地重建：这个回调挂在**每一次**词典元数据写入上（导入每本、
    // 类型自愈每本、隐藏/折叠/语言开关），就地重建会把总代价推成 O(N²)。真正的
    // 装载推迟到下次要用引擎时，批量写入期间的 N 次排期塌成 1 次装载。
    final b = bucketDictPaths(entries);
    final Map<String, String> termLanguages = termDictLanguagesOf(entries);
    dictRepo.noteEngineTermDictionaries(<String>[
      for (final String p in b.term) path.basename(p),
    ]);
    FushiDicts.scheduleTyped(
      termPaths: b.term,
      freqPaths: b.freq,
      pitchPaths: b.pitch,
      kanjiPaths: b.kanji,
      termLanguages: termLanguages,
    );
    _lastScheduledDictBuckets = b;
    _lastScheduledTermLanguages = termLanguages;
  }

  /// 最近一次排期给引擎的分桶结果（两条装载路径排期时都记下）。
  ///
  /// 只服务「查词视图换了」这一种重排（[_rescheduleDictsForLookupView]）：作品会话进出、
  /// `:popup` 进程镜像会话每次换新对象都会触发它，装载集合多半没变（作品配置开着的词典
  /// 常是激活配置的子集），没变就不该把整套词典卸了重装。元数据写入路径不比较——同名
  /// 词典重导入后路径不变、字节变了，必须照样重装（BUG-171）。
  ({
    List<String> term,
    List<String> freq,
    List<String> pitch,
    List<String> kanji,
  })?
  _lastScheduledDictBuckets;

  /// 最近一次排期时随 term 桶交给引擎的词典语言（[termDictLanguagesOf]）。语言是装载
  /// 时的属性，变了就得重装，所以与分桶一起比较。
  Map<String, String> _lastScheduledTermLanguages = const <String, String>{};

  /// [b] 与 [_lastScheduledDictBuckets] 逐桶相同（同序同路径），且 term 词典的语言
  /// [termLanguages] 也没变。
  bool _sameAsLastScheduledDictBuckets(
    ({
      List<String> term,
      List<String> freq,
      List<String> pitch,
      List<String> kanji,
    })
    b,
    Map<String, String> termLanguages,
  ) {
    final last = _lastScheduledDictBuckets;
    return last != null &&
        _samePaths(last.term, b.term) &&
        _samePaths(last.freq, b.freq) &&
        _samePaths(last.pitch, b.pitch) &&
        _samePaths(last.kanji, b.kanji) &&
        mapEquals(_lastScheduledTermLanguages, termLanguages);
  }

  static bool _samePaths(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 查词视图换了一份（作品会话装上 / 撤下 / 弹窗进程镜像了新会话）后的引擎重排：
  /// 装载集合（激活配置 ∪ 作品会话视图）与上次排期相同就什么都不做（返回 false）；
  /// 变了就走异步排期（物化探测同启动路径），返回 true，由调用方分批让出地装载
  /// （[FushiDicts.loadPendingAsync]）——不能用同步排期把整套重装推给下一次查词，
  /// 那会在 UI isolate 上一口气装完全部词典（反馈 r9SgiayKxa 修复的审查意见）。
  Future<bool> _rescheduleDictsForLookupView() => _scheduleDictPathsAsync(true);

  /// 测试观察点：[_rescheduleDictsForLookupView]（只排期，不装载）。
  @visibleForTesting
  Future<bool> debugRescheduleDictsForLookupViewForTest() =>
      _rescheduleDictsForLookupView();

  /// BUG-2504 不变式「同步 FFI 装载只碰已物化的字节」对**两条**装载路径都成立。
  /// [_rebuildDictPathsCacheAsync] 经 [_dictResources] 探；同步的
  /// [_rebuildDictPathsCache] 挂在每一次词典元数据写入上（隐藏 / 折叠 / 语言开关 /
  /// 导入每本），它没有预算再探一遍，就复用 [_dictResources] 的结论
  /// （[DictResourceAvailability.isLoadable]）：探过且没证明可读的目录不进引擎；
  /// **没探过的目录放行**（刚导入 / 互联传输落盘的词典是本进程自己写的字节）。
  ///
  /// BUG-4510：物化状态只在这一个对象里，单调累积、同一目录至多一个在途探测；
  /// 在途探测全部回报完且有新目录变可读时只重装一次引擎（[_reloadDictsAfterLateMaterialize]），
  /// 不再「每条回报 → 重装 → 对全部目录再起 worker」地自我喂养。
  late final DictResourceAvailability _dictResources = DictResourceAvailability(
    onLateReport: (String dir, String? error) => debugPrint(
      '[Fushi] dict resource materialized after budget: '
      '${path.basename(dir)}${error == null ? '' : ' (error: $error)'}',
    ),
    onLateReady: () => unawaited(_reloadDictsAfterLateMaterialize()),
  );

  /// 预算后 worker 把剩余目录全部拉回本地后的一次重装：字节已到本地是确定信号，
  /// 不该等下次冷启动才装上（被跳过的词典对用户完全不可见：列表还在、开关还开、
  /// 查词没结果）。重装里的 [DictResourceAvailability.resolve] 不会再探已物化 /
  /// 在途的目录。
  Future<void> _reloadDictsAfterLateMaterialize() async {
    try {
      await _rebuildDictPathsCacheAsync();
      dictRepo.clearDictionaryResultsCache();
      dictionarySearchAgainNotifier.notifyListeners();
    } catch (e, st) {
      ErrorLogService.instance.log('AppModel.lateDictReload', e, st);
    }
  }

  /// 查词管线预热：跑几次真实查询，把 native 侧的去屈折表、mmap 页、Dart 侧的
  /// 结果构建路径都热一遍，用户第一次查词就不必等这些冷启动成本。
  ///
  /// 三条纪律，都是被启动卡死这件事逼出来的：
  /// 1. **等首帧画完再开始**。`searchDictionary` 里的 FFI lookup 是同步的，放在
  ///    初始化尾巴上就是首帧前的又一段主 isolate 阻塞。预热是优化，不该跟「让
  ///    用户看到界面」抢时间。
  /// 2. **串行 + 每次之间让出**，而不是 `Future.wait` 三条并发。它们本来就跑在
  ///    同一个 isolate 上，"并发"只是把三次同步阻塞连成一段更长的阻塞，还刚好
  ///    骗过了看起来很安全的 `unawaited`。
  /// 3. 失败只记日志。预热失败绝不能影响 app 可用性。
  Future<void> _warmUpSearchAfterFirstFrame() async {
    try {
      // 首帧还没画时等它画完；已经画过则立即返回下一帧的结束点。
      await WidgetsBinding.instance.endOfFrame;
      final String warmupChar = JapaneseLanguage.instance.helloWorld.substring(
        0,
        1,
      );
      final List<(String, bool)> warmups = <(String, bool)>[
        (JapaneseLanguage.instance.helloWorld, false),
        ('$warmupChar?', true),
        ('$warmupChar*', true),
      ];
      for (final (String term, bool wildcards) in warmups) {
        await searchDictionary(
          searchTerm: term,
          searchWithWildcards: wildcards,
          useCache: false,
        );
        await Future<void>.delayed(Duration.zero);
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.searchWarmup', e, stack);
      debugPrint('[Fushi] search warmup failed (non-fatal): $e');
    }
  }

  /// 本进程是否已经跑过一轮 [_migrateDictionaryRedirectFlags]。
  bool _redirectFlagsMigrated = false;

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
            lyrics: musicLyrics,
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
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel.migrateAudioOnlyVideosToMusic',
        e,
        stack,
      );
    }
  }

  /// 本进程是否已经跑过启动期那一轮 [_upgradeDictionaryFormats]。
  bool _dictFormatUpgradeStarted = false;

  /// 正在跑的那一轮（启动期或词典页按钮发起的）；同一时刻只跑一轮。
  Future<void>? _dictFormatUpgradeRunning;

  /// 还停在旧格式、可以升级的词典本数（词典页据此显示升级入口；0 = 不显示）。
  final ValueNotifier<int> dictFormatUpgradePending = ValueNotifier<int>(0);

  /// 启动期（首帧之后）的词典维护：先检查存量词典的磁盘格式（有待升级的问用户），再
  /// 补写 redirect 标记。串行：两者都逐本读词典，并发只会互相抢 IO；升级在前，补写
  /// 标记时读到的就是升级后的记录文件。只挂在主进程 init 路径上（查词弹窗进程不跑）。
  Future<void> _runDictionaryStartupMaintenance() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!_dictFormatUpgradeStarted) {
      _dictFormatUpgradeStarted = true;
      await _upgradeDictionaryFormats(fromUser: false);
    }
    await _migrateDictionaryRedirectFlags();
  }

  /// 词典页「升级」按钮：用户点按钮本身就是同意，不再弹确认框。
  Future<void> upgradeDictionaryFormatsNow() =>
      _upgradeDictionaryFormats(fromUser: true);

  /// 存量词典升级到当前磁盘格式，编排见 [DictionaryFormatUpgradeCoordinator]：先不占
  /// 词典写锁静默检查（常态启动到此为止，不挡下载 / 自动更新，旧式词典一个字节都不
  /// 写）；有待升级的先征得用户同意（拍板台 pr3554）——启动期弹一次确认框（点过「以后
  /// 再说」就不再弹，只在词典页留入口），词典页按钮直接算同意；同意了才占写锁、亮状态
  /// 行升级，升级过就异步重载引擎让新格式生效、重载后静默补跑一遍清旧文件。失败 /
  /// 不适用只记日志（词典仍按旧格式可用）。
  Future<void> _upgradeDictionaryFormats({required bool fromUser}) {
    final Future<void>? running = _dictFormatUpgradeRunning;
    if (running != null) return running;
    final Future<void> run = _runDictionaryFormatUpgrade(
      fromUser: fromUser,
    ).whenComplete(() => _dictFormatUpgradeRunning = null);
    _dictFormatUpgradeRunning = run;
    return run;
  }

  Future<void> _runDictionaryFormatUpgrade({required bool fromUser}) async {
    try {
      final DictionaryFormatUpgradeRun result =
          await DictionaryFormatUpgradeCoordinator(
            controller: dictionaryDownloadController,
            dictDirs: () => <String>[
              for (final Dictionary d in dictRepo.dictionaries)
                path.join(dictionaryResourceDirectory.path, d.name),
            ],
            tidy: FushiDicts.tidyDictionaryFormats,
            upgrade: FushiDicts.upgradeDictionaryFormats,
            confirm: fromUser ? (_) async => true : _confirmDictFormatUpgrade,
            reload: _rebuildDictPathsCacheAsync,
            settleOldEngine: FushiDicts.whenBackgroundBorrowsSettled,
            message: (int done, int total) =>
                t.dict_upgrade_format_progress(done: done, total: total),
            log: (String tag, Object info) =>
                ErrorLogService.instance.log(tag, info),
          ).run();
      final FushiDictUpgradeReport? cleanup = result.cleanup;
      final FushiDictUpgradeReport? upgraded = result.upgrade;
      dictFormatUpgradePending.value = cleanup != null
          ? cleanup.pending.length
          : upgraded != null
          ? upgraded.failed.length
          : result.pending.length;
      if (upgraded != null && upgraded.anyUpgraded) {
        debugPrint(
          '[Fushi] dictionary format upgraded: '
          '${upgraded.upgraded.map(path.basename).join(', ')}',
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        DictionaryFormatUpgradeCoordinator.logTag,
        e,
        stack,
      );
    }
  }

  /// 启动期的升级确认框。点过「以后再说」的不再弹（词典页的入口照常在）；没有可用的
  /// 界面上下文时不升级（下次启动再问）。
  Future<bool> _confirmDictFormatUpgrade(int pendingCount) async {
    if (prefsRepo.dictFormatUpgradePromptDismissed) return false;
    final BuildContext? context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return false;
    final bool accepted = await showFushiConfirmDialog(
      context: context,
      icon: FushiIcons.upgrade,
      title: t.dict_upgrade_format_prompt_title,
      message: t.dict_upgrade_format_prompt_body(count: pendingCount),
      confirmLabel: t.dict_upgrade_format_prompt_confirm,
      cancelLabel: t.dict_upgrade_format_prompt_later,
      barrierDismissible: false,
    );
    if (!accepted) await prefsRepo.setDictFormatUpgradePromptDismissed();
    return accepted;
  }

  /// 给存量释义词典补写 `redirect_glossary.flag`（[FushiDicts.ensureRedirectFlags]）。
  ///
  /// 装载只读这份标记、不扫描（扫描是整本、单本最多约 1 s）；缺标记的旧词典在查词时
  /// 只能逐条检测纯重定向 glossary。这里在首帧之后逐本放到后台 isolate 补写，下一次
  /// 装载词典时生效。已有有效标记的由原生侧直接返回，第二次启动起基本零成本。
  /// 与删 / 覆盖词典的串行化在 [FushiDicts.ensureRedirectFlags] 里（借用账本 + 映射
  /// 释放作用域内不开新扫描）；本轮被推迟的下次启动再补。失败只记日志。
  Future<void> _migrateDictionaryRedirectFlags() async {
    if (_redirectFlagsMigrated) return;
    _redirectFlagsMigrated = true;
    try {
      final List<String> dirs = <String>[
        for (final Dictionary d in dictRepo.dictionaries)
          if (d.type == DictionaryType.term)
            path.join(dictionaryResourceDirectory.path, d.name),
      ];
      if (dirs.isEmpty) return;
      final FushiRedirectFlagReport report =
          await FushiDicts.ensureRedirectFlags(dirs);
      final List<String> unreadable = <String>[
        for (final String dir in report.unreadable)
          // 扫描途中被删掉的目录读不了是正常的，不记。
          if (await Directory(dir).exists()) path.basename(dir),
      ];
      if (unreadable.isNotEmpty) {
        ErrorLogService.instance.log(
          'AppModel.redirectFlagMigration',
          'redirect_glossary.flag 补写失败（读不了）: ${unreadable.join(', ')}',
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.redirectFlagMigration', e, stack);
    }
  }

  /// 启动/Profile 切换用的词典引擎装载。
  ///
  /// 与同步的 [_rebuildDictPathsCache] 的区别不只是「用 await 包一层」：装载本身
  /// 是分批让出的（[FushiDicts.loadPendingAsync]），每装一本把控制权还给事件循环
  /// 一次。词典多的设备上这一步可能要好几秒，一口气同步跑完会连带冻掉两层启动
  /// 看门狗（它们都是 Timer），把「慢」变成「无逃生口地卡死」。
  ///
  /// 分批让出解决的是「慢」，解决不了「单本装载本身卡死」：每本 `addTermDict` 仍是
  /// 主 isolate 上的同步 FFI，C++ 侧整读 + mmap 触页。BUG-2504：macOS iCloud
  /// 「优化储存空间」/ Windows OneDrive「按需文件」会把 `~/Documents` 下的词典文件
  /// 驱逐成 dataless（「仅云端」），同步读它会在内核里无限期等云端回填，两层 Timer
  /// 看门狗在同步阻塞期间根本不会触发。所以装载前先在后台 isolate 做触读物化探测
  /// （[materializeDictResources]），本次只装预算内证明了「字节在本地」的词典。
  Future<void> _rebuildDictPathsCacheAsync() async {
    await _scheduleDictPathsAsync();
    // 在这里就把它装完（而不是留给第一次查词）：启动期是有预算做这件事的地方，
    // 而且分批让出后它不再阻塞首帧。
    await FushiDicts.loadPendingAsync();
  }

  /// 词典引擎的联合过滤器（派生索引，见 [FushiDicts.unionFilterCacheDirectory]）落
  /// 平台缓存目录：不进数据根，不随「更改数据位置」搬、不在备份范围里，被清掉只是
  /// 下次装载后重建。主进程与查词弹窗进程共用同一份文件。
  ///
  /// 缓存目录拿不到（平台通道不可用）不是装载词典的前提：留空，引擎改在内存里建
  /// 同一份过滤器，查词结果不变，只是每次装载后多花一次构建。
  Future<void> _ensureDictIndexCacheDirectory() async {
    if (FushiDicts.unionFilterCacheDirectory != null) return;
    try {
      FushiDicts.unionFilterCacheDirectory = (await AppPaths.areaDirectory(
        kAppHostAreas[HostSubsystemArea.dictionaryFilterCache],
      )).path;
    } on Exception catch (e) {
      debugPrint(
        '[Fushi] dict index cache dir unavailable, in-memory only: $e',
      );
    }
  }

  /// [_rebuildDictPathsCacheAsync] 的前半段：目录 exists + 物化探测 + 类型自愈 +
  /// 排期，**不装载**。启动期只有这一段是「数据根 IO、可能因盘掉线永不返回」，
  /// 套 12s 看门狗；装载本身（[FushiDicts.loadPendingAsync]）每本之间让出、耗时随
  /// 词典数线性增长，不是挂死，套看门狗只会把「词典多、盘慢」误判成启动失败
  /// （BUG-4510：121 本词典、8s 物化预算之后只剩 4s 给装载，启动直接进错误屏）。
  ///
  /// 返回是否真的排了期：[onlyIfChanged] 为真且分桶结果与上次排期相同
  /// （[_sameAsLastScheduledDictBuckets]）时不排期，返回 false。
  Future<bool> _scheduleDictPathsAsync([bool onlyIfChanged = false]) async {
    await _ensureDictIndexCacheDirectory();
    final dictList = dictRepo.dictionaries;
    final List<String> paths = <String>[
      for (final d in dictList)
        path.join(dictionaryResourceDirectory.path, d.name),
    ];
    final existsResults = await Future.wait([
      for (final p in paths) Directory(p).exists(),
    ]);
    // BUG-2504：不变式「同步 FFI 装载只碰已物化的字节」。对存在的目录逐文件在后台
    // isolate 触读 1 字节（File Provider / OneDrive 读任意字节就把整个文件拉回本地），
    // 预算内确认全部可读的才进本次装载；超时 / 读失败的本次跳过（它们的探测 isolate
    // 继续跑完把文件拉回来，下次启动就能装）。所有平台统一走这条，毫秒级代价。
    final List<String> existingDirs = <String>[
      for (var i = 0; i < paths.length; i++)
        if (existsResults[i]) paths[i],
    ];
    final DictResourceResolution materialized = await _dictResources.resolve(
      existingDirs,
    );
    final Set<String> readyDirs = materialized.ready.toSet();
    // 类型自愈只探已证明物化的目录（同步读，见 [_migrateDictionaryTypes]）。
    _migrateDictionaryTypes();
    if (materialized.pending.isNotEmpty || materialized.failed.isNotEmpty) {
      final String summary = <String>[
        if (materialized.pending.isNotEmpty)
          '超时未物化（本次跳过，后台继续拉回）: '
              '${materialized.pending.map(path.basename).join(', ')}',
        for (final MapEntry<String, String> e in materialized.failed.entries)
          '读失败（本次跳过）: ${path.basename(e.key)} → ${e.value}',
      ].join('\n');
      ErrorLogService.instance.log(
        'AppModel.dictResourceMaterialize',
        'BUG-2504 词典资源未全部物化，本次装载跳过 '
            '${materialized.pending.length + materialized.failed.length} 本 / '
            '${existingDirs.length} 本：\n$summary',
      );
      debugPrint(
        '[Fushi] dict resources not materialized, skipping this load:\n'
        '$summary',
      );
    }
    final states = _engineLoadStates(dictList);
    await _assessDictionaryFileHealth(
      dictList: dictList,
      states: states,
      paths: paths,
      exists: existsResults,
      probeFailed: materialized.failed,
    );
    final List<DictPathEntry> entries = <DictPathEntry>[
      for (var i = 0; i < dictList.length; i++)
        dictPathEntryOf(
          type: dictList[i].type,
          path: paths[i],
          // 目录存在但没在预算内证明可读 → 本次当不存在处理，不进引擎。
          exists: existsResults[i] && readyDirs.contains(paths[i]),
          hidden: states[i].hidden,
          metadata: states[i].metadata,
          order: dictList[i].order,
          languageOverride: dictList[i].languageOverride,
        ),
    ];
    final b = bucketDictPaths(entries);
    final Map<String, String> termLanguages = termDictLanguagesOf(entries);
    if (onlyIfChanged && _sameAsLastScheduledDictBuckets(b, termLanguages)) {
      return false;
    }
    dictRepo.noteEngineTermDictionaries(<String>[
      for (final String p in b.term) path.basename(p),
    ]);
    FushiDicts.scheduleTyped(
      termPaths: b.term,
      freqPaths: b.freq,
      pitchPaths: b.pitch,
      kanjiPaths: b.kanji,
      termLanguages: termLanguages,
    );
    _lastScheduledDictBuckets = b;
    _lastScheduledTermLanguages = termLanguages;
    return true;
  }

  /// BUG-5489：已登记词典的文件状态判定（异步装载路径，每次排期都重判一遍）。
  ///
  /// 装载链路对「目录不在 / 读不到」的词典只是不进引擎，界面上什么都看不出来——这里把
  /// 同一份 exists 结果与物化探测的失败，加上资源根可读性与必需文件齐全性，判成
  /// [DictionaryFileIssue]，发布到 [DictionaryFileHealthMonitor]。**只判定、不删除**：
  /// 资源根列不出来（外部存储未挂载 / 没权限）时一律判「暂时读不到」，不当成删除。
  Future<void> _assessDictionaryFileHealth({
    required List<Dictionary> dictList,
    required List<({bool hidden, Map<String, String> metadata})> states,
    required List<String> paths,
    required List<bool> exists,
    required Map<String, String> probeFailed,
  }) async {
    final bool rootReadable = await dictionaryResourceRootReadable(
      dictionaryResourceDirectory,
    );
    final List<bool> complete = await Future.wait(<Future<bool>>[
      for (var i = 0; i < paths.length; i++)
        exists[i] && !probeFailed.containsKey(paths[i])
            ? dictionaryFilesComplete(paths[i])
            : Future<bool>.value(false),
    ]);
    final Map<String, DictionaryFileIssue> issues =
        <String, DictionaryFileIssue>{};
    for (var i = 0; i < dictList.length; i++) {
      final DictionaryFileIssue? issue = classifyDictionaryFiles(
        rootReadable: rootReadable,
        dirExists: exists[i],
        filesComplete: complete[i],
        probeError: probeFailed[paths[i]],
      );
      if (issue != null) issues[dictList[i].name] = issue;
    }
    _publishDictionaryFileHealth(dictList, states, issues);
  }

  /// 同步重建路径（每次词典元数据写入都会走）上的复查：**只撤销、不新增**——重新导入 /
  /// 删除之后，已标出问题的那几本若文件回来了（或词典已不在列表里）就撤掉标记；新问题
  /// 只由异步路径判（它有资源根可读性与物化探测的结论）。没有问题时零 IO。
  void _recheckDictionaryFileHealthSync(
    List<Dictionary> dictList,
    List<({bool hidden, Map<String, String> metadata})> states,
  ) {
    final DictionaryFileHealth current =
        DictionaryFileHealthMonitor.instance.value;
    if (current.isHealthy) return;
    final Map<String, DictionaryFileIssue> issues =
        <String, DictionaryFileIssue>{};
    for (final Dictionary d in dictList) {
      final DictionaryFileIssue? issue = current.issueOf(d.name);
      if (issue == null) continue;
      final String p = path.join(dictionaryResourceDirectory.path, d.name);
      final bool recovered =
          Directory(p).existsSync() &&
          _dictResources.isLoadable(p) &&
          dictionaryFilesCompleteSync(p);
      if (!recovered) issues[d.name] = issue;
    }
    _publishDictionaryFileHealth(dictList, states, issues);
  }

  void _publishDictionaryFileHealth(
    List<Dictionary> dictList,
    List<({bool hidden, Map<String, String> metadata})> states,
    Map<String, DictionaryFileIssue> issues,
  ) {
    int total = 0;
    int missing = 0;
    int unreadable = 0;
    for (var i = 0; i < dictList.length; i++) {
      final Dictionary d = dictList[i];
      if (states[i].hidden || d.type != DictionaryType.term) continue;
      total++;
      switch (issues[d.name]) {
        case DictionaryFileIssue.missing:
          missing++;
        case DictionaryFileIssue.unreadable:
          unreadable++;
        case null:
          break;
      }
    }
    final DictionaryFileHealth health = DictionaryFileHealth(
      issues: Map<String, DictionaryFileIssue>.unmodifiable(issues),
      lookupTermTotal: total,
      lookupTermMissing: missing,
      lookupTermUnreadable: unreadable,
    );
    final DictionaryFileHealthMonitor monitor =
        DictionaryFileHealthMonitor.instance;
    if (monitor.value == health) return;
    monitor.value = health;
    // 进数据位置取证环（BUG-5490）：有问题、或环里记过问题而现在恢复了才记（文本没变
    // 不占条目）；一直正常的设备一条都不写。`:popup` 进程不记：同一份环文件只由主进程
    // 写，免得两个进程整份重写互相覆盖。
    const String source = 'AppModel.dictionaryFiles';
    if (!_isDictionaryPopupProcess &&
        (!health.isHealthy ||
            ErrorLogService.instance.lastDataLocation(source) != null)) {
      ErrorLogService.instance.logDataLocationIfChanged(
        source,
        health.describe(resourceRoot: dictionaryResourceDirectory.path),
      );
    }
  }

  List<DictionarySearchResult> get dictionaryHistory =>
      dictRepo.dictionaryHistory;

  /// 冷启动后查词历史还在后台装载：[dictionaryHistory] 暂时为空，不等于「没查过词」。
  bool get dictionaryHistoryLoading =>
      _dictionaryRepoReady && dictRepo.dictionaryHistoryLoading;

  /// 查词历史装载落定（没有在途装载时立即完成）。
  Future<void> get dictionaryHistoryLoaded => _dictionaryRepoReady
      ? dictRepo.dictionaryHistoryLoaded
      : Future<void>.value();

  // ── audio & media streams (delegated to AudioController) ────────────

  Stream<void> get currentMediaPauseStream => audioCtrl.currentMediaPauseStream;

  Stream<void> get playPauseHeadsetActionStream =>
      audioCtrl.playPauseHeadsetActionStream;

  /// Used to check whether or not the app is currently using a media source.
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
  String? get subtitleFontFamily => _subtitleFontFamily;

  /// [FontTarget.gameLookup] 在 **Flutter 侧**解析出的字体链（texthooker 页面等
  /// 游戏文本面用），由 [refreshAppFont] 注册进引擎。
  ///
  /// 与 native hook 浮窗同一个用户设置、两端各取所能：native 分层窗只吃第一条裸
  /// sfnt（`AppFontLoader.resolveForNativeOverlay`），Flutter 侧能解码 WOFF/WOFF2
  /// 且能整链缺字回退，所以这里走 `resolveAndLoadAll` 取全链。
  List<String> _gameLookupFontFamilies = const <String>[];

  /// 游戏文本字体链；空 = 用户没设，调用方退回主题默认（appUi 链）。
  List<String> get gameLookupFontFamilies => _gameLookupFontFamilies;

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
        for (final Map<String, dynamic> row in _srsCardFonts)
          Map<String, dynamic>.unmodifiable(row),
      ]);

  /// [FontTarget.srsCard] 整链解析并注册进引擎后的 family 名（供原生渲染）。
  List<String> _srsCardFontFamilies = const <String>[];
  List<String> get srsCardFontFamilies =>
      List<String>.unmodifiable(_srsCardFontFamilies);

  /// Loads **all** enabled entries of the `appUiFonts` target as the app-wide UI
  /// font chain (registering each file with the Flutter engine via
  /// [AppFontLoader]) and rebuilds the theme. Falls back to the display
  /// language's system fonts when none is usable. Safe to call repeatedly — a
  /// no-op when the resolved chain is unchanged.
  Future<void> refreshAppFont() async {
    final ReaderSettings settings = ReaderSettings(_database);
    await settings.refreshFromDb();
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

  ThemeMode get themeMode => themeNotifier.themeMode;
  ThemeData get theme => themeNotifier.theme;
  ThemeData get darkTheme => themeNotifier.darkTheme;

  ColorScheme buildColorScheme(Brightness brightness) =>
      themeNotifier.buildColorScheme(brightness);

  /// Get the sentence to be used by the [SentenceField] upon card creation.
  FushiTextSelection getCurrentSentence() {
    if (isMediaOpen) {
      return _currentMediaSource!.currentSentence;
    } else {
      MediaType mediaType = mediaTypes.values.toList()[currentHomeTabIndex];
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
      MediaType mediaType = mediaTypes.values.toList()[currentHomeTabIndex];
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
  Future<void> reloadDictionariesFromDb() async {
    await dictRepo.loadFromDb();
    await _rebuildDictPathsCacheAsync();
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
    // _onCacheRebuild (_rebuildDictPathsCache → engine reload) and drops the
    // search result caches so the next lookup re-merges in the new order. We
    // still have to nudge any already-open lookup page to re-query — otherwise
    // its current result keeps the old order until it is reopened or the app
    // restarts. Mirrors the delete paths (BUG-355).
    await dictRepo.reorderDictionarySection(newDictionaries, moved: moved);
    dictionarySearchAgainNotifier.notifyListeners();
  }

  /// 参与查词的服务器托管词典（见 [DictionaryRepository.remoteDictionaries]）。
  List<RemoteDictionary> get remoteDictionaries => dictRepo.remoteDictionaries;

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

  /// 把开关写到**各 host**（含没开「用于查词」的）上名为 [name] 的目录行——「两者」
  /// 行的开关镜像（[DictionaryRepository.setCatalogRowsHiddenNamed]）。这些行被本机
  /// 同名词典遮住、不参与查词，不用重查。
  Future<void> setCatalogRowsHiddenNamed(String name, bool hidden) =>
      dictRepo.setCatalogRowsHiddenNamed(name, hidden);

  /// 忘掉一条服务器上已没有的词典的目录行与设置。
  Future<void> forgetRemoteDictionary(String hostId, String name) =>
      dictRepo.forgetRemoteDictionary(hostId, name);

  /// 忘掉一台 host 的全部服务器词典设置（解除配对时可选）。
  Future<void> forgetRemoteDictionaryHost(String hostId) =>
      dictRepo.forgetRemoteDictionaryHost(hostId);

  /// 配对列表里每台 host（[remoteDictionaryHostIdOf] 口径）的展示名：配对记下的
  /// 设备名，没有时用地址。词典管理页的来源标签与 host 提示用它。
  Future<Map<String, String>> remoteDictionaryHostNames() async {
    final Map<String, String> names = <String, String>{};
    for (final FushiClientUrl u in await SyncRepository(
      _database,
    ).getFushiClientUrls()) {
      final String id = remoteDictionaryHostIdOf(u);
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
    final List<FushiClientUrl> urls = await SyncRepository(
      _database,
    ).getFushiClientUrls();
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
      final String id = remoteDictionaryHostIdOf(u);
      if (!seen.add(id)) continue;
      final List<RemoteDictionary>? catalog = catalogs[id];
      if (catalog == null || catalog.isEmpty) continue;
      out.add(
        RemoteDictionaryHostSource(
          hostId: id,
          name: names[id] ?? id,
          lookupEnabled: urls.any(
            (FushiClientUrl c) =>
                remoteDictionaryHostIdOf(c) == id && c.lookupEnabled,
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
    if (_dictionaryRepoReady) await dictRepo.reloadRemoteDictionaries();
  }

  /// 每台 host 本次运行里最近一次互联往返的结局（来源卡片的在线 / 连不上）。与查词
  /// 路径同一份（[_remoteDictionaryReachability]，BUG-4692）。
  Map<String, RemoteDictionaryHostReachability>
  get remoteDictionaryHostReachability => _remoteDictionaryReachability.hosts;

  /// 有没有服务器词典目录服务（主进程才有；弹窗进程没有，来源卡片不给刷新钮）。
  bool get canRefreshRemoteDictionaries => _remoteDictionaryCatalog != null;

  /// 只刷新一台 host 的服务器词典目录（来源卡片的刷新）；没有目录服务时什么也不做。
  Future<void> refreshRemoteDictionaryHost(String hostId) async {
    await _remoteDictionaryCatalog?.refreshHost(hostId);
  }

  /// 词典管理页「推送到 <服务器>」的候选 host：已配对、开着「用它查词典」的 host
  /// （[remoteDictionaryHostIdOf] 口径）。
  Future<Set<String>> remoteDictionaryPushHostIds() async =>
      remoteDictionaryLookupHostIdsOf(
        await SyncRepository(_database).getFushiClientUrls(),
      );

  /// 按 host 推送 / 下载单本词典的服务（与目录服务同在主进程；弹窗进程没有 = null，
  /// 管理页不给这两个动作）。导入后走与同步一样的 [refreshAfterSyncRun]。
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
            onPostRun: refreshAfterSyncRun,
          ),
        );
  late final OwnedSlot<DictionaryTransferService>
  _dictionaryTransferServiceSlot = OwnedSlot<DictionaryTransferService>(
    'dictionaryTransferService',
    (DictionaryTransferService _) {},
  );

  /// 本机给一本服务器词典起显示名（设备本地，见
  /// [DictionaryRepository.setRemoteDictionaryLocalDisplayName]）。
  Future<void> setRemoteDictionaryLocalDisplayName(
    RemoteDictionary dictionary,
    String? displayName,
  ) => dictRepo.setRemoteDictionaryLocalDisplayName(dictionary, displayName);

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
        // 通用 init 循环与 refreshPrefCache 按 mediaSources 遍历，自动接管本源初始化。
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
  }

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
    final Future<void> run = _initialiseOnce();
    _initInFlight = run;
    return run.whenComplete(() {
      if (identical(_initInFlight, run)) _initInFlight = null;
    });
  }

  /// One-shot initialisation body. Never call directly — always go through
  /// [initialise] so the in-flight guard holds.
  Future<void> _initialiseOnce() async {
    try {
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
        onMigrationError: (Object e, StackTrace stack) => ErrorLogService
            .instance
            .log('AppModel.migrateLegacyBooksDirectory', e, stack),
      );

      StartupTimeline.mark('data-roots');
      debugPrint('[Fushi] init: Drift database');
      ErrorLogService.instance.markInitStep('open-database（Drift 打开 fushi.db）');
      // 更新前还原点的元数据记下写它的 app 版本（fushi_core 自己不知道版本号）。
      RestorePointStore.appVersion = runningVersion;
      // 上次「恢复更新前的数据」崩在中途：在主库与复习库的任何连接之前补完。
      await RestorePointStore(_databaseDirectory.path).recoverPendingRollback();
      // Android 主进程里替辅助进程执行写入的无界面引擎（BUG-5542）在主界面开主库之前交出主库。
      final DatabaseSession session = await _openDatabaseSession(
        FushiDatabase(_databaseDirectory.path),
        label: 'main',
        srs: (
          isMainProcess: true,
          beforePrimaryOpen: Platform.isAndroid
              ? SrsWriteRelayHostChannel.claimPrimary
              : null,
        ),
      );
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
        unawaited(musicLoudness.schedule());
        unawaited(musicVideoAutoMatch.schedule());
      };
      // 游戏来源扫完 → 游戏库缓存重载 + 新游戏后台补封面（反馈 9Rm_8JEkGM）。
      onGameSourceScanned = (List<String> created) =>
          unawaited(adoptSourceScannedGames(galgameRepo, created));

      // Sync-pref maintenance, before any repository loads them or sync runs:
      // 1) recover device-local sync config if a previous backup import crashed
      //    after overwriting the DB but before re-applying the preserved keys;
      // 2) fold the deprecated "SMB"(WebDAV-gateway) config into WebDAV;
      // 3) migrate the mutually-exclusive `backendType==fushiServer` interconnect
      //    selection to the independent interconnect toggle (interconnect and a
      //    cloud backup backend can now coexist).
      StartupTimeline.mark('db-open+srs-host');
      await BackupRestoreService.recoverPendingRestore(_databaseDirectory.path);
      // 覆盖导入保留的覆盖前快照过了保留期就删（维护者 2026-11-16 拍板）。放在
      // recoverPendingRestore 之后：它可能刚把半途中断的覆盖导入收尾、换上新快照。
      await BackupRestoreService.pruneExpiredOverwriteSnapshot(
        _databaseDirectory.path,
      );

      // 沙箱重定位自愈：数据根被**平台**挪走后，把库里的绝对路径重基过去。
      //
      // iOS 每次安装/更新都会换掉 app 容器 UUID，文件随容器走、库里记的旧路径
      // 集体悬空 —— 症状是「更新一次，整个书架全部『找不到书籍文件』」，每次更新
      // 复发。这一步必须在**任何消费路径的东西读库之前**跑（下面的 SyncRepository
      // 迁移、各 repository 的 load、媒体历史都要读路径列），也必须在
      // recoverPendingImport **之后**：崩在半途的备份导入恢复出来的库同样带着
      // 导出设备的旧根，要一起重基。
      //
      // 自愈失败只上报、不阻塞启动：用户至多回到修复前的状态，绝不能因为对账
      // 出错而进不去 app（台账故意不写，下次启动会重试）。
      StartupTimeline.mark('pending-restore');
      // 改写了全库路径、或被磁盘反证拒绝的，都要能从反馈日志里看见（反馈
      // RCv76PPoiJ 时这一步做了什么完全无迹可查）。
      for (final String note in AppPaths.androidLocationCorrections) {
        ErrorLogService.instance.logDataLocation(
          'AppPaths.androidLocation',
          note,
        );
      }
      // 拍板台 review-library-anchor-both-roots：两个书库根都有书、主库作证选定之后，
      // 把散在落选根里的书并回书库根（先改写库内路径再搬文件；有内容不同的同名文件
      // 就整次放弃、什么都不动）。必须在台账重基之前：并完之后库里不再有落选根前缀的
      // 路径，台账若停在落选根，重基抽样也不会被那几本散书反证拦下。
      final Directory? strayLibraryRoot = AppPaths.androidStrayLibraryRoot;
      if (strayLibraryRoot != null) {
        final AndroidStrayMergeOutcome merge =
            await AndroidStrayLibraryMerge.run(
              db: _database,
              libraryRoot: _appDirectory,
              strayRoot: strayLibraryRoot,
              supportRoot: _databaseDirectory.path,
            );
        ErrorLogService.instance.logDataLocation(
          'AppPaths.androidStrayLibrary',
          '${strayLibraryRoot.path} → ${_appDirectory.path}：${merge.describe()}',
        );
      }
      final SandboxRelocationOutcome relocation =
          await SandboxRelocation.reconcile(
            db: _database,
            documentsRoot: _appDirectory.path,
            supportRoot: _databaseDirectory.path,
            onError: (Object e, StackTrace stack) => ErrorLogService.instance
                .log('AppModel.sandboxRelocation', e, stack),
          );
      if (relocation.isNoteworthy) {
        ErrorLogService.instance.logDataLocation(
          'AppModel.sandboxRelocation',
          relocation.toString(),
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
      // 清理工具整树删掉）。必须在书库根判定、散书合并、沙箱重定位之后：此刻的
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
      _prefsRepo = PreferencesRepository(_database);
      // 下载根的唯一取值口：在线漫画书架、音乐插件下载等不经 AppModel 的消费方
      // 都从 [DownloadRoot.current] 拿当前下载布局（「下载」设置里那一个目录）。
      DownloadRoot.install(currentDownloadLayout);
      // 导入 / 归组后的合集 AI 排序（自动路径）按偏好里的 AI 指派决定发不发请求；
      // 每次现取，设置页改了立即生效。弹窗进程不装，自动路径在那边是 no-op。
      installCollectionAiOrderSettings(_prefsRepo);
      // 音乐列表 / 网格的「色块 / 列表」样式记忆（按视图种类分键）读写这份仓库。
      MusicViewStyleStore.instance.bind(prefsRepo);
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
          prefs: _prefsRepo!,
          nameLanguage: () => appLocale.toLanguageTag(),
        ),
      );
      // AI 库管家自动路径（spec 2026-11-18 §9，默认关，用户自己打开后才跑）：开着时
      // 接管上面那套自动整理的触发点（scheduleAutomaticLibraryOrganize 内部转交）。
      // 编排器经进程级操作上下文拿操作目录，根组件登记前那几次触发什么都不做。
      installLibraryCurateAutomatic(
        LibraryCurateAutoHost(
          settings: _prefsRepo!,
          autoOn: () => _prefsRepo!.libraryCurateAuto,
          aiModuleEnabled: () => isAiModuleEnabled(moduleVisibility),
        ),
      );
      // Anki 制卡设置的存储换成 Drift（并把 SharedPreferences 旧值一次性搬过来），
      // 再做依赖它的后端选择（[PlatformServices.init] 读设置选 AnkiConnect / 同步
      // 客户端）。两步都必须早于下面任何 loadSettings（ensureDefaultProfile 会快照
      // Anki 设置），否则读到的是 SP 那份进程内旧缓存（反馈 fiwDIpFep7）。
      await installDriftAnkiSettingsStore(() => _database);
      StartupTimeline.mark('anki-settings-store');
      await platformServices.init();
      final BaseAnkiRepository ankiRepo = platformServices
          .createAnkiRepository();
      final profileRepo = ProfileRepository(
        _database,
        ankiRepo,
        // BUG-1994：切 profile 时「这本词典装没装」只认磁盘目录。闭包是惰性的，
        // 只在 applyProfile（用户操作）里调，那时 late 的资源目录早已就位。
        isDictionaryInstalled: isDictionaryInstalledOnDisk,
      );
      _ownDictionaryRepository(
        session,
        () => DictionaryRepository(
          session.database,
          onCacheRebuild: _rebuildDictPathsCache,
          // 查词历史在首帧之后才落进内存（见下方 deferHistory），到了让首页词典页重画。
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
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
        prefsRepo.loadFromDb().then((_) => _applyStatDayResetHour()),
        profileRepo.ensureDefaultProfile(),
        // 查词历史不挡首帧：十条历史是几 MB 的 JSON，同步解析要几百毫秒
        // （实测 Windows 370-566 ms，手机更久），在后台 isolate 里解完再通知重画。
        dictRepo.loadFromDb(deferHistory: true),
        mediaHistoryRepo.loadFromDb(),
      ]);
      StartupTimeline.mark('repositories-load');
      // 全局「远程查词」开关并入每台 host 的「用这台服务器查词典」：原先关着的，把
      // 已配对 host 的开关一次性关掉，更新后不会突然开始向服务器查词 / 拉目录。必须
      // 先于目录服务启动（它一启动就给查词 host 拉目录）；改了配对列表就让词典仓库
      // 按新的 host 集合重读。
      if (await prefsRepo.settleRemoteLookupHostSwitches(
        SyncRepository(_database),
      )) {
        await dictRepo.reloadRemoteDictionaries();
      }
      // v153：服务器托管词典目录（词典仓库已装载，目录对账后让它重读）。
      _startRemoteDictionaryCatalog();
      _forwardPreferenceChanges(session);
      navRailExpandedNotifier.value = prefsRepo.navRailExpanded;
      // 封面模式默认是音画同步片段：2026-09-28 被钉成 GIF 的存量安装在这里迁一次。
      await prefsRepo.settleMiningImageModeInstallDefault();
      // 阅读器工具栏样式一次性强制悬浮（含各 Profile 快照），之后尊重用户选择。
      await prefsRepo.settleReaderToolbarStyleFloating();
      // 「挖词目标」出厂默认：新装 Fushi 复习、老用户照旧 Anki 且复习模块保持关（不提醒）。
      // 推荐包回执是设备本地文件、不随备份恢复消失：据它认出「新用户在引导里导入了推荐包」。
      await prefsRepo.settleSrsMiningTargetInstallDefault(
        freshOnboardingPackImport: await RecommendedPackTutorialState(
          appDirectory,
        ).hasImportReceipt,
      );
      // 旧内置 BT 站（#2563 删除）→ 用户 BT 站：老用户首次启动迁一次，新装不迁。
      // 必须在首页首帧写 first_time_setup 之前判、在任何消费方读 btSites 之前跑。
      await _settleLegacyBuiltinBtSites();
      // 复习默认开之后，新装用户从不经过 [setModuleEnabled] 打开复习，那里「第一次打开
      // 复习时把日界设成凌晨 4 点（与 Anki 一致）」的落点就够不着：在这里补同一条规则。
      // 只在日界从没设过时写（老用户迁移后复习是关的，走不到这里）。
      // 经模块可见性判：正式版构建里复习整体缺席，不该替用户改统计日界。
      if (moduleVisibility.isEnabled(ModuleId.srs) &&
          prefsRepo.getPref(kStatDayResetHourPrefKey) == null) {
        await setStatDayResetHour(SrsDayContext.defaultRolloverHour);
      }
      // TexthookerService 是没有 ref 的进程级单例：接上现读偏好的读取器，不推副本。
      // 推副本要在启动 / 改开关 / 切 Profile 各补一次，漏了切 Profile 那次开关就停在
      // 旧 Profile 的值上（BUG-5609）。
      bindTexthookerPreferenceReaders(TexthookerService.instance, prefsRepo);
      // 代理是**进程级**网络出口配置，却只存在偏好里；同步层的单例（GoogleDriveAuth 等）
      // 拿不到 AppModel，以前就只能各自裸连——BUG-1348 的谷歌云盘登录超时正是如此。四个
      // 代理读取器的绑定已下沉到 `PreferencesRepository.loadFromDb()`（偏好变得可读的
      // 那一刻），这样弹窗词典等**其它**入口不必各自记得补一行——漏一处就是一整个进程
      // 拿不到用户选的模式/凭据。这里只留更新专用的那个。
      appUpdateDownloadSourceReader = () => prefsRepo.updateDownloadSource;
      // 主入口与精简词典入口共用装配，并等系统代理就绪后再启动网络服务。
      StartupTimeline.mark('pref-settles');
      await installAppNetworkBindings();
      StartupTimeline.mark('network-bindings');
      _applyEmbeddedTorrentProxy();
      _applyMemoryPolicy();
      // BUG-1647：lazy getter 可能已提前建过实例；替换前先取消其重试定时器，
      // 否则旧定时器会拿着旧 repository 继续同步。
      _mediaTrackingServiceSlot.replace(session, _buildMediaTrackingService);
      _startTrackingPlugins();
      // 互联「来源共享」收插件时用的本机插件体系（同步编排在别处建，经全局装配点取）。
      sourceSharePluginStores = sourceSharePluginStoresOf;
      sourceSharePrefWriter = prefsRepo.replaceSharedSourceListPref;
      // Media tracking module: decided once from existing sign-ins (before
      // the first sync asks the switch).
      await prefsRepo.settleTrackingModuleInstallDefault(
        hasPluginSignIn: await _trackingPluginManager?.hasAnySignIn() ?? false,
      );
      // After the module default is settled: the token move below removes
      // the Bangumi token preference that decision reads.
      _installBundledTrackingPlugins();
      // Does nothing while the module is off (the service asks the switch).
      unawaited(mediaTrackingService.syncNow());

      final Map<String, String> prefsSnapshot = prefsRepo.prefsSnapshot;

      // 背景图偏好存文件名，先解析目录，首帧就能拼出路径（BUG-5370）。构造与载入
      // 之间不让出事件循环，别处读不到一个还没载入偏好的主题。
      final Directory pageBackdropDir =
          await ThemeNotifier.resolvePageBackdropImageDirectory();
      themeNotifier = ThemeNotifier(_database, () => textTheme)
        ..usePageBackdropImageDirectory(pageBackdropDir);
      themeNotifier.loadFromPrefsSnapshot(prefsSnapshot);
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
        kAppHostAreas[HostSubsystemArea.dictionaryResources].pathUnder(
          appDirectory.path,
        ),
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
          dictionaryResourceDirectory
              .create(recursive: true)
              .then(
                (_) =>
                    purgePendingDictionaryDeletes(dictionaryResourceDirectory),
              ),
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
      if (!prefsRepo.containsKey(kOverrideThumbnailPrefixMigratedPrefKey)) {
        final bool clean = await migrateOverrideThumbnailPrefixes(
          db: _database,
          thumbnailsDirectory: thumbnailsDirectory,
        );
        if (clean) {
          await prefsRepo.setPref(
            kOverrideThumbnailPrefixMigratedPrefKey,
            true,
          );
        }
      }

      // TODO-1260：内部对每本词典的资源目录做 exists() 探测（数据根派生），同样叠超时。
      ErrorLogService.instance.markInitStep(
        'rebuild-dict-paths（词典资源目录 exists + 物化探测）',
      );
      await _guardInitIo('rebuild-dict-paths', _scheduleDictPathsAsync());
      // 装载不套看门狗：逐本让出、只是慢不是挂（见 [_scheduleDictPathsAsync]）。
      ErrorLogService.instance.markInitStep('load-dicts（词典引擎装载）');
      await FushiDicts.loadPendingAsync();

      StartupTimeline.mark('dict-paths');
      _localAudioManager = LocalAudioManager(
        prefsRepo: prefsRepo,
        databaseDirectory: _databaseDirectory,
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
      _dictImportManager = DictionaryImportManager(
        dictRepo: dictRepo,
        resourceDirectory: _dictionaryResourceDirectory,
        formats: dictionaryFormats,
      );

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
      _attachMediaSourceDatabase(session);
      final readerSettings = ReaderSettings(_database);
      await readerSettings.loadFromPrefsSnapshot(prefsSnapshot);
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
      final Future<List<String>> srsCardFontsF =
          AppFontLoader.resolveAndLoadAll(srsCardFonts);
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
      WorkProfileScope.instance.addListener(_onWorkProfileScopeChanged);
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

      // BUG-207: load the shortcut registry only AFTER ReaderFushiSource has
      // run initialise() (which populates its in-memory preference cache from
      // the DB). Reading shortcut_bindings_json before the cache is loaded saw
      // an empty cache -> null -> resetToDefaults, and getPreference's
      // cache-miss write-through clobbered the saved JSON with 's:null',
      // permanently dropping the user's custom keys on every launch. Mirrors the
      // profile-switch path (refreshPrefCache: refresh source caches first, then
      // loadShortcutRegistry).
      StartupTimeline.mark('enhancements+actions+sources');
      await loadShortcutRegistry(
        shortcutRegistry,
        ReaderFushiSource.instance,
        defaultTargetPlatform,
      );

      debugPrint(
        '[Fushi] init: search preload (deferred to after first frame)',
      );
      StartupTimeline.mark('shortcuts');
      unawaited(_warmUpSearchAfterFirstFrame());
      unawaited(_runDictionaryStartupMaintenance());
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
      // 上个进程被杀 / 崩溃留在书库根的导入残留（`.tmp-*` 暂存、`.bak-*` 让位旧树、
      // 拷到一半的半成品）：开库后清一次，不等下一次导入才清（BUG-4841，#3722 c07
      // 遗留）。Android 就地重建拷贝回退期间被杀时，这一步把 bak 还原成完整的书。
      // 每进程只跑一次、失败只记日志；导入入口等的是同一个 Future。
      unawaited(EpubImporter.ensureImportResidueSwept(_database));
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
      unawaited(musicLoudness.schedule());
      unawaited(musicVideoAutoMatch.schedule());

      StartupTimeline.mark('post-init-kicks');
      debugPrint('[Fushi] init: DONE');
      // TODO-1260：启动正常跑完，清掉启动步进面包屑（否则下次启动会误报上次 hang）。
      ErrorLogService.instance.clearInitStep();
      _isInitialised = true;
      // TODO-855: prime the prefs-version watermark from the freshly loaded
      // cache (keeps refreshPrefCacheIfChanged consistent if ever reused here).
      _lastSeenPrefsVersion = prefsRepo.prefsVersion;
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
      if (isMigrationReadonly) {
        notifyListeners();
        return;
      }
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
      // Start the LAN sync server now if hosting is enabled, so it runs app-wide
      // for the whole session instead of only while the sync settings page is on
      // screen (BUG-085). Fire-and-forget: a bind failure self-disables + is
      // logged and must never break app init.
      // 模块门（sync）：这两条都是「同步与备份 + 互联」专属后台——服务器要绑端口
      // 起发现广播，监听器要挂 DB 订阅并按写入推同步。关掉 sync 模块后不再自启，
      // 代价是本机不再作为互联 host 被别的设备发现/连接，合集增删也不再自动推送。
      if (modules.isEnabled(ModuleId.sync)) {
        if (modules.isEnabled(ModuleId.games)) _configureGameStreamLibrary();
        unawaited(
          syncServerController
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
      if (fushiApiServerEnabled) {
        // fail-open：自启动失败绝不阻塞 init、不改开关语义，但必须留痕（BUG-911），
        // 与邻居 startSyncServer / refreshBrowserExtensionCopy 一致记日志，避免静默吞异常。
        unawaited(
          startFushiApiServer().catchError((Object e, StackTrace s) {
            ErrorLogService.instance.log(
              'AppModel.startFushiApiServer.autostart',
              e,
              s,
            );
            // 端口被占：开关已被复位，用户却毫不知情——交给启动提醒弹出说明。
            if (e is SyncServerPortInUseException) {
              fushiApiStartupPortConflict.value = e.port;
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
          refreshBrowserExtensionCopy().catchError((Object e, StackTrace s) {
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
      if (texthookerEnabled) {
        TexthookerWsClientManager.instance.start(texthookerUrls);
      }
      // TODO-861③：启动 check-due 词典自动更新（前台、静默、不弹错）。fire-and-forget，
      // 失败自吞 + 记日志，绝不阻塞 / 中断 app init（守卫见 maybeAutoUpdateDictionaries）。
      //
      // BUG-3887 续：先接手上一个进程留下的在途词典下载（iOS 进程被系统回收），再跑
      // 自动更新——两者共用 controller 的互斥锁，自动更新先抢到锁会让接手白等一轮。
      unawaited(() async {
        try {
          await resumeInterruptedDictionaryDownloads();
        } catch (e, s) {
          ErrorLogService.instance.log(
            'AppModel.resumeInterruptedDictionaryDownloads',
            e,
            s,
          );
        }
        try {
          await maybeAutoUpdateDictionaries();
        } catch (e, s) {
          ErrorLogService.instance.log(
            'AppModel.maybeAutoUpdateDictionaries',
            e,
            s,
          );
        }
      }());
      // 番剧下载：启动 qb 完成监听 + 自动入库（fire-and-forget；未配置 qb 时每
      // tick 直接返回，无网络开销，绝不阻塞/中断 init）。
      // 模块门（downloads）：番剧下载完成监听是「下载中心」专属后台（计划仓储 +
      // 完成轮询 + 自动入库）。关掉 downloads 后不再自启，代价是已推给 qb / 内置引擎
      // 的种子下完后不会被自动识别入库（种子本身照常下完，重开模块后下一 tick 补上）。
      //
      // 门只加在调用点：[startAnimeDownloadService] 函数体内部顺序敏感（懒建 session、
      // resume 剪枝哨兵），守卫测试按源码顺序扫它，绝不能把判断插进函数中段。
      //
      // BUG（反馈 cliIUL82nf）：启动与「功能模块」开关走同一个入口
      // [ensureAnimeDownloadServiceRunning]，模块门也只在那里判一次——以前只有
      // 这里起服务，会话中途打开「浏览」不补跑，内置引擎就一直被判成未就绪。
      unawaited(ensureAnimeDownloadServiceRunning());
      // 推荐包（9.5 GB zip）的包目录进场收尾：删掉「已导入」的残包、搬改名前的旧
      // 半截文件，再把下载阶段对齐磁盘。
      //
      // BUG-2109：收尾必须挂在**启动必经路径**上，不能挂新手引导页 ——
      // 推荐包本身是一份含 settings 类目的备份，导入时 `preferences` 表被整层
      // 替换，`onboarding_completed` 随之变成 true，导入后的那次重启根本不会再
      // 打开引导页，9.5 GB 就永久留在盘上。
      //
      // BUG-2109：但它**不能**挂进 `_guardInitIo` 那批启动关键 IO：那层是 12s
      // 硬超时，同批其它任务全是毫秒级 mkdir，而删 9.5 GB（外置卡 / FAT32 /
      // 网络盘）超 12s 完全可能 —— 清个残包把启动干成错误屏。它不是启动关键
      // IO，放到这里 fire-and-forget。
      //
      // BUG-2109：同时这也是 `stage` 在新进程里唯一的对盘点。不跑它，stage 永远
      // 停在 idle，设置 → 系统里那行（判据是 `isActive`）就不渲染：下完没导入就
      // 关 app 的用户，重开后磁盘上躺着的 9.5 GB 既看不见也导不了。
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
    } on DataRootUnavailableException catch (e, stack) {
      // BUG-815: a custom data root IS configured but is currently unreachable
      // (slow/sleeping/disconnected drive). AppPaths.resolve threw INSTEAD of
      // silently deriving the empty default location — the DB was never opened
      // (no session exists, so retry is a clean re-run). Surface a
      // dedicated "data location unavailable" escape screen (Retry / explicit
      // opt-in-to-default); do NOT set _initError so the generic error screen
      // doesn't shadow it. The real data is untouched on e.configuredPath.
      debugPrint('[Fushi] init PAUSED (data root unavailable): $e\n$stack');
      ErrorLogService.instance.log(
        'AppModel.initialise.dataRootUnavailable',
        e,
        stack,
      );
      _dataRootUnavailable = e;
      notifyListeners();
    } on FushiDatabaseDowngradeException catch (e, stack) {
      // The DB is newer than this build. drift refused to open it WITHOUT
      // touching the file (no DROP / migration ran). Surface a dedicated,
      // non-retryable notice instead of the generic init-error screen, and
      // STOP — never continue init, never delete or rebuild the DB.
      debugPrint('[Fushi] init REFUSED (DB downgrade): $e\n$stack');
      ErrorLogService.instance.log('AppModel.initialise.downgrade', e, stack);
      _downgradeError = e;
      _initError = '$e';
      notifyListeners();
    } on UnsupportedLegacySchemaException catch (e, stack) {
      // 库比本版本能升级的下限还老（低于最低 schema 门槛，或只有改名前的
      // hibiki.db）。开库在任何迁移语句之前被拒，文件原样保留。与降级同理：专屏、
      // 不重试、不继续 init、绝不删库重建。
      debugPrint('[Fushi] init REFUSED (legacy schema): $e\n$stack');
      ErrorLogService.instance.log(
        'AppModel.initialise.legacySchema',
        e,
        stack,
      );
      _legacySchemaError = e;
      _initError = '$e';
      notifyListeners();
    } on FushiDatabaseUnrecoverableException catch (e, stack) {
      // TODO-905: the WAL/sidecar recovery ladder already ran inside the open
      // path and exhausted — the main fushi.db is corrupt. Surface a dedicated,
      // actionable notice (restore backup / clear data) instead of looping the
      // generic Retry button forever against the same un-openable file.
      debugPrint('[Fushi] init FAILED (DB unrecoverable): $e\n$stack');
      ErrorLogService.instance.log(
        'AppModel.initialise.unrecoverableDb',
        e,
        stack,
      );
      _unrecoverableDbError = e;
      _initError = '$e';
      notifyListeners();
    } catch (e, stack) {
      debugPrint('[Fushi] init FAILED: $e\n$stack');
      ErrorLogService.instance.log('AppModel.initialise', e, stack);
      _initError = '$e';
      notifyListeners();
    }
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
      await refreshForWarmDictionaryPopup();
      return;
    }
    // 一进来就标记：下面的词典装载（BUG-5489 文件状态判定）要知道自己在 `:popup` 进程里，
    // 不去写主进程那份数据位置取证环。
    _isDictionaryPopupProcess = true;
    try {
      debugPrint('[Fushi-popup] init: PackageInfo + DeviceInfo');
      _packageInfo = await PackageInfo.fromPlatform();
      _mediaTrackingAppVersion = _packageInfo.version;

      debugPrint('[Fushi-popup] init: directories');
      await _prepareRuntimeDirectories();

      debugPrint('[Fushi-popup] init: Drift database');
      // TODO-905 D3: the :popup process must NOT delete a poisoned -wal/-shm
      // sidecar (the main process owns recovery); it backs off on IOERR.
      final DatabaseSession session = await _openDatabaseSession(
        FushiDatabase(_databaseDirectory.path, isMainProcess: false),
        label: 'popup',
        srs: (isMainProcess: false, beforePrimaryOpen: null),
      );

      _prefsRepo = PreferencesRepository(_database);
      await prefsRepo.loadFromDb();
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
      themeNotifier.loadFromPrefsSnapshot(prefsRepo.prefsSnapshot);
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
      _applyStatDayResetHour();
      _forwardPreferenceChanges(session);
      // BUG-1647：同主进程路径，替换前取消旧实例可能挂起的重试定时器。
      _mediaTrackingServiceSlot.replace(session, _buildMediaTrackingService);

      _ownDictionaryRepository(
        session,
        () => DictionaryRepository(
          session.database,
          onCacheRebuild: _rebuildDictPathsCache,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
      );
      // 系统语音兜底（「朗读声音」里的系统语音预设拿不到 AppModel）按已装词典
      // 的词头语言定语言：现读，词典增删即时生效（BUG-3669）。
      systemTtsDictionaryLanguages = () => installedDictionarySourceLanguages;
      // 制卡抽取并发按低内存模式现算（引擎不持有 AppModel）。
      ImmersionMiningEngine.lowMemoryModeReader = () => prefsRepo.lowMemoryMode;
      await dictRepo.loadFromDb();
      // 同主进程：全局「远程查词」并入每台 host 的开关（幂等，主进程先跑过就是
      // no-op）。更新后第一次查词可能先拉起弹窗进程，不能只靠主进程迁移。
      if (await prefsRepo.settleRemoteLookupHostSwitches(
        SyncRepository(_database),
      )) {
        await dictRepo.reloadRemoteDictionaries();
      }
      // 本进程没有目录服务：后台再探测由查词客户端自己做（BUG-4692），判死的 host
      // 不在查词路径上重付连接超时。
      _remoteDictionaryReachability.probe = _probeRemoteDictionaryHost;

      mediaHistoryRepo = MediaHistoryRepository(_database);
      await mediaHistoryRepo.loadFromDb();

      _browserDirectory = Directory(
        AppStorageArea.browser.pathUnder(appDirectory.path),
      );
      _thumbnailsDirectory = Directory(
        AppStorageArea.thumbnails.pathUnder(appDirectory.path),
      );
      _dictionaryResourceDirectory = Directory(
        kAppHostAreas[HostSubsystemArea.dictionaryResources].pathUnder(
          appDirectory.path,
        ),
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
      await _rebuildDictPathsCacheAsync();

      _localAudioManager = LocalAudioManager(
        prefsRepo: prefsRepo,
        databaseDirectory: _databaseDirectory,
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
      _attachMediaSourceDatabase(session);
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

      // 弹窗进程也要加载用户的快捷键绑定：弹窗内的「上/下一个词条」（Alt+滚轮）由
      // popup_settings_injection 把 shortcutRegistry 里的滚轮绑定注入给 popup.js，
      // 不加载就只能发默认值、用户改的键在这个进程里不生效。与主 initialise() 同样
      // 排在 ReaderFushiSource.initialise() 之后（BUG-207：偏好缓存必须先就位，
      // 否则读到空缓存会把用户快照写成 's:null'）。
      await loadShortcutRegistry(
        shortcutRegistry,
        ReaderFushiSource.instance,
        defaultTargetPlatform,
      );

      // 反馈 kEFPY4cuKZ：主进程正打开一部带作品级配置的作品时，本进程的查词 / 制卡 / 主题
      // 按同一份作品配置生效（镜像进本 isolate 的 [WorkProfileScope]）。
      WorkProfileScope.instance.addListener(_onWorkProfileScopeChanged);
      await mirrorMainProcessWorkSession();

      debugPrint('[Fushi-popup] init: DONE');
      _isInitialised = true;
      // TODO-855: prime the prefs-version watermark from the freshly loaded
      // cache so the first warm-reuse lookup doesn't trigger a redundant reload.
      _lastSeenPrefsVersion = prefsRepo.prefsVersion;
      notifyListeners();
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.popupInit', e, stack);
      debugPrint('[Fushi-popup] init FAILED: $e\n$stack');
      _initError = '$e';
      notifyListeners();
    }
  }

  /// Reload the preference cache from the database, e.g. after a profile
  /// switch has written new values.
  Future<void> refreshPrefCache() async {
    await prefsRepo.refreshFromDb();
    // 统计日界随 Profile 走：切 Profile / 别的进程改过偏好后重新镜像进
    // FushiDatabase.statDayResetHour，否则新 Profile 一直按旧日界切「今天」直到重启
    // （BUG-5073）。
    _applyStatDayResetHour();
    navRailExpandedNotifier.value = prefsRepo.navRailExpanded;
    for (final sourceMap in mediaSources.values) {
      for (final source in sourceMap.values) {
        await source.refreshPreferencesFromDb();
      }
    }
    await themeNotifier.refreshFromDb();
    // The Anki backend choice (AnkiConnect on mobile / sync client) is process
    // state derived from the Anki settings row; re-derive it so a backend switch
    // made in another process (main app ↔ :popup / floating dict) or by a profile
    // switch takes effect here too (fiwDIpFep7).
    await platformServices.restoreAnkiBackendSelection();
    // Shortcut bindings are profile-scoped: reload the live registry from the
    // (now-refreshed) source preference so a profile switch takes effect
    // immediately instead of only after an app restart.
    await loadShortcutRegistry(
      shortcutRegistry,
      ReaderFushiSource.instance,
      defaultTargetPlatform,
    );
    // TODO-855: after a full reload the in-memory cache holds the latest DB
    // version, so advance the watermark to keep refreshPrefCacheIfChanged from
    // immediately reloading again.
    _lastSeenPrefsVersion = prefsRepo.prefsVersion;
  }

  /// TODO-855: refresh the preference cache only when the persisted prefs
  /// version in the DB differs from the last value this process reconciled
  /// against. This is the warm-reuse :popup hot path: a separate process whose
  /// cache survives across external lookups but never observes the main app's
  /// profile switches / preference edits directly. A single indexed
  /// [PreferencesRepository.readPrefsVersionFromDb] row read replaces the
  /// previous unconditional full-table [refreshPrefCache] on every lookup; the
  /// expensive reload now happens only when something actually changed.
  ///
  /// Returns whether a reload happened. Callers that hold Riverpod state derived
  /// from preferences outside the pref cache (the Anki view model / repository
  /// chain and the profile view model, which snapshot the Anki settings) must
  /// invalidate it on `true` — see [invalidateAnkiStateAfterPrefsChange].
  Future<bool> refreshPrefCacheIfChanged() async {
    final int dbVersion = await prefsRepo.readPrefsVersionFromDb();
    if (dbVersion == _lastSeenPrefsVersion) return false;
    await refreshPrefCache();
    // refreshPrefCache already advanced _lastSeenPrefsVersion from the reloaded
    // cache; align it to the value we just read so a concurrent writer between
    // the read and the reload can still be detected on the next call.
    _lastSeenPrefsVersion = dbVersion;
    return true;
  }

  /// Android app 外查词（`:popup` 进程）热复用前的跨进程对账：常驻进程只在冷启动
  /// 装载一次状态，主进程之后的改动它都看不见。三件事：
  ///
  /// 1. 偏好：[refreshPrefCacheIfChanged]（`prefs_version` 一行读门控）；变过时顺带按主进程
  ///    发布的作品会话重新镜像（[mirrorMainProcessWorkSession]）。
  /// 2. 词典元数据（顺序 / 启用 / 折叠 / 改名 / 增删）：住在 `dictionary_metadata`
  ///    表、不抬 `prefs_version`，以前只在冷启动读一次——主进程「词典管理」改完，
  ///    app 外查词要杀进程才生效（BUG-3662）。变了就照 [reloadDictionariesFromDb]
  ///    重载引擎、清查词缓存。
  /// 3. 本地音频库：配置在偏好里，原生侧的库句柄要重新推（偏好变了才推）。
  ///
  /// 返回偏好是否变过：变过时调用方还要丢掉由 Anki 设置派生的 Riverpod 状态
  /// （[invalidateAnkiStateAfterPrefsChange]）。
  Future<bool> refreshForWarmDictionaryPopup() async {
    final bool prefsChanged = await refreshPrefCacheIfChanged();
    // 主进程发布的作品会话随 `prefs_version` 一起变：偏好变过才可能要换镜像。
    if (prefsChanged) await mirrorMainProcessWorkSession();
    if (await dictRepo.reloadMetadataIfChangedInDb()) {
      await _rebuildDictPathsCacheAsync();
      dictRepo.clearDictionaryResultsCache();
      dictionarySearchAgainNotifier.notifyListeners();
    }
    if (prefsChanged) await _prepareLocalAudioForPlayback();
    return prefsChanged;
  }

  // ── sync pref helpers (delegated to PreferencesRepository) ──────────

  dynamic _getPref(String key, {dynamic defaultValue}) =>
      prefsRepo.getPref(key, defaultValue: defaultValue);

  Future<void> _setPref(String key, dynamic value) =>
      prefsRepo.setPref(key, value);

  // _bindLocalAudioDbForNativeHandler moved to LocalAudioManager.bindForNativeHandler

  // _rowToDictionary, _dictionaryToCompanion, _persistDictionary
  // moved to DictionaryRepository.

  // ── Theme delegates (logic moved to ThemeNotifier) ──────────────────

  static Map<String, ThemePreset> get themePresets =>
      ThemeNotifier.themePresets;

  static ColorScheme buildPresetColorScheme(
    ThemePreset preset,
    Brightness brightness, {
    bool pureBlack = false,
  }) => ThemeNotifier.buildPresetColorScheme(
    preset,
    brightness,
    pureBlack: pureBlack,
  );

  static String themeLabel(String key) => ThemeNotifier.themeLabel(key);

  String get appThemeKey => themeNotifier.appThemeKey;

  /// 只换主题键、不碰取色覆盖：给「不是用户在选主题」的写入（删掉当前自定义主题后
  /// 指回剩余主题）。用户选主题一律走 [pickAppThemeKey]。
  Future<void> setAppThemeKey(String key) => themeNotifier.setAppThemeKey(key);

  /// 用户选主题的唯一入口（设置页色卡、自定义主题编辑页「应用」、`config set
  /// appearance.theme`、控制通道 `select=true`）：先关掉正在生效的背景图 / 图标取色
  /// 覆盖，再切主题键，同一批落库，见 [ThemeNotifier.pickAppThemeKey]。
  Future<void> pickAppThemeKey(String key) =>
      themeNotifier.pickAppThemeKey(key);

  /// 正在覆盖所选主题配色的取色来源（没有覆盖为 null），主题选择处据此提示。
  ThemeAccentOverrideSource? get activeAccentOverrideSource =>
      themeNotifier.activeAccentOverrideSource;

  /// 阅读器纸色用的主题键：当前明暗下显式选的纸色优先，否则跟随 app 主题偏好
  /// 原值（见 [ThemeNotifier.readerThemeKey]）。
  String get readerThemeKey => themeNotifier.readerThemeKey;

  /// 「跟随主题」时阅读器纸色所跟的主题键（偏好原值，可能是旧纸色 id）。
  String get readerFollowThemeKey => themeNotifier.storedAppThemeKey;

  /// 阅读器纸色（拍板台 vJSj4RsKFt）：浅色 / 深色各一份，null = 跟随 app 主题。
  String? readerPaperFor({required bool dark}) =>
      themeNotifier.readerPaperFor(dark: dark);
  Future<void> setReaderPaper({required bool dark, String? key}) =>
      themeNotifier.setReaderPaper(dark: dark, key: key);

  /// 「纯黑深色背景」开关（原「纯黑」预设的语义）。
  bool get pureBlackDark => themeNotifier.pureBlackDark;
  Future<void> setPureBlackDark(bool value) =>
      themeNotifier.setPureBlackDark(value);

  /// 外壳样式（侧栏样式 / 库页布局 / 平滑圆角 / 封面取色）。
  ShellRailStyle get shellRailStyle => themeNotifier.shellRailStyle;
  Future<void> setShellRailStyle(ShellRailStyle value) =>
      themeNotifier.setShellRailStyle(value);
  ShellContentLayout get shellContentLayout => themeNotifier.shellContentLayout;
  Future<void> setShellContentLayout(ShellContentLayout value) =>
      themeNotifier.setShellContentLayout(value);
  ShellBlockArrangement get shellBlockArrangement =>
      themeNotifier.shellBlockArrangement;
  Future<void> setShellBlockArrangement(ShellBlockArrangement value) =>
      themeNotifier.setShellBlockArrangement(value);
  Future<void> resetShellBlockArrangement() =>
      themeNotifier.resetShellBlockArrangement();
  bool get shellSmoothCorners => themeNotifier.shellSmoothCorners;
  Future<void> setShellSmoothCorners(bool value) =>
      themeNotifier.setShellSmoothCorners(value);

  // TODO-930: multi custom theme list delegation. The UI (theme swatch row +
  // CustomThemePage) talks to AppModel, so mirror ThemeNotifier's list API here
  // exactly like the legacy flat custom_theme_* getters above.
  List<CustomThemeEntry> get customThemes => themeNotifier.customThemes;
  CustomThemeEntry? customThemeById(String id) =>
      themeNotifier.customThemeById(id);
  String? get selectedCustomThemeId => themeNotifier.selectedCustomThemeId;
  CustomThemeEntry? get activeCustomThemeEntry =>
      themeNotifier.activeCustomThemeEntry;
  Future<void> upsertCustomTheme(CustomThemeEntry entry) =>
      themeNotifier.upsertCustomTheme(entry);
  Future<void> deleteCustomTheme(String id) =>
      themeNotifier.deleteCustomTheme(id);
  Future<void> selectCustomTheme(String id) =>
      themeNotifier.selectCustomTheme(id);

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
    einkMode: einkMode,
    pureBlack: pureBlackDark,
    systemPrimaryColor: systemPrimaryColor,
  );

  String get brightnessMode => themeNotifier.brightnessMode;
  Future<void> setBrightnessMode(String mode) =>
      themeNotifier.setBrightnessMode(mode);

  /// 墨水屏模式（E-ink）：全局纯黑白主题 + 关动画 + 阅读器/弹窗高对比。
  bool get einkMode => themeNotifier.einkMode;
  Future<void> setEinkMode(bool value) => themeNotifier.setEinkMode(value);

  /// 墨水屏「每 N 页全刷」间隔（0 = 关）。偏好层未就绪（精简初始化 / 测试
  /// harness）时回落「关」——阅读器翻页计数绝不能因为偏好没加载而崩。
  int get einkFullRefreshInterval =>
      _prefsRepo?.einkFullRefreshInterval ?? kEinkFullRefreshIntervalDefault;
  Future<void> setEinkFullRefreshInterval(int value) =>
      prefsRepo.setEinkFullRefreshInterval(value);

  /// 墨水屏全刷方式（自动 = 设备厂商全刷优先，否则黑屏闪刷）。
  EinkFullRefreshMethod get einkFullRefreshMethod =>
      _prefsRepo?.einkFullRefreshMethod ?? EinkFullRefreshMethod.auto;
  Future<void> setEinkFullRefreshMethod(EinkFullRefreshMethod method) =>
      prefsRepo.setEinkFullRefreshMethod(method);

  /// 全 app 唯一的全刷计数器：小说 / 漫画阅读器翻页时调 `notePageTurn`，根
  /// Stack 顶层的 [EinkFullRefreshHost] 画黑屏闪刷。设置每次翻页现读。
  late final EinkFullRefreshController einkFullRefresh =
      EinkFullRefreshController(
        settings: () =>
            (interval: einkFullRefreshInterval, method: einkFullRefreshMethod),
        device: AndroidEinkRefresh.instance,
      );

  /// 功能层表面材质（导航 / 底部弹层 / 对话框的毛玻璃），与颜色主题正交。
  FushiGlassMaterial get glassMaterial => themeNotifier.glassMaterial;
  Future<void> setGlassMaterial(FushiGlassMaterial value) =>
      themeNotifier.setGlassMaterial(value);

  /// BUG-1718：查词弹窗「CSS 尾段」供给器——词典包自带 CSS（`FushiDicts.dictionaryStyles`，
  /// mdx 导入落成的词典目录 `styles.css`）+ 用户全局/单典自定义 CSS，随查词响应按 revision
  /// 门控下发给浏览器扩展弹窗。与 in-app 弹窗注入的 `window.dictionaryStyles` /
  /// `globalDictCSS` / `customDictCSS` 同源（popup_settings_injection 的 tail 段），
  /// 三镜像消费方是同一份 `popup.js`，不得只喂其中一处。
  ///
  /// 实例按三个数据源缓存，避免在查词热路径上重复哈希数百 KB 的词典 CSS：
  /// 词典自带样式（可达数百 KB）按 **map 身份** 判——`FushiDicts._rebuildStylesCache` 只在
  /// 词典集合变化时整体换新实例；用户自定义 CSS（每次读偏好都重新 jsonDecode，身份必变但
  /// 体量极小）按 **内容** 判。任一变化即重建实例 ⇒ 新 revision ⇒ 扩展下次查词全量取一次。
  RemotePopupDictionaryCss? _browserExtensionPopupCss;

  RemotePopupDictionaryCss browserExtensionPopupDictionaryCss() {
    final Map<String, String> styles = FushiDicts.dictionaryStyles;
    // 与 in-app 注入同源：扩展也必须吃到可视化规则的编译产物，否则同一份
    // popup.js 在两个宿主里呈现不一致。
    final String globalCss = effectiveGlobalDictCSS;
    final Map<String, String> customCss = effectiveCustomDictCSS;
    // 词典改名（v95）：必须一并进下面的缓存判定——否则改完名命中旧实例、
    // revision 不变，扩展永远拉不到新名。
    final Map<String, String> displayNames = dictionaryDisplayNameOverrides;
    // 词典字体：与 in-app 弹窗同一份「词典字体」设置（按指纹 memo，未变时返回同一实例）。
    final ExtensionDictionaryFont font = browserExtensionDictionaryFont(this);
    return _browserExtensionPopupCss = _popupDictionaryCssReusing(
      _browserExtensionPopupCss,
      styles: styles,
      globalCss: globalCss,
      customCss: customCss,
      displayNames: displayNames,
      font: font,
    );
  }

  /// 反馈 biLEesNqWb：[browserExtensionPopupDictionaryCss] 按浏览器扩展所选的**非激活**
  /// 配置算：可视化样式规则 / 全局与单典自定义 CSS / 词典改名 / 词典字体都取 [view]；
  /// 词典包自带的 styles.css 是已装词典的文件（全局事实），与 App 共用。按配置各留一份
  /// 实例，内容不变时 revision 不变，扩展不重复拉。
  RemotePopupDictionaryCss browserExtensionPopupDictionaryCssForView(
    ProfileSettingsView view,
  ) {
    final List<DictStyleRule> rules = decodeDictStyleRules(
      view.prefs.dictStyleRulesRaw,
    );
    final RemotePopupDictionaryCss css = _popupDictionaryCssReusing(
      _browserExtensionPopupCssByProfile[view.profileId],
      styles: FushiDicts.dictionaryStyles,
      globalCss: mergeGeneratedAndAuthoredCss(
        buildGlobalDictStyleCss(rules),
        view.prefs.globalDictCSS,
      ),
      customCss: _compileCustomDictCss(rules, view.prefs.customDictCSS),
      displayNames: dictionaryDisplayNameOverridesOf(view.dictionaries),
      font: browserExtensionDictionaryFontForView(this, view),
    );
    _browserExtensionPopupCssByProfile[view.profileId] = css;
    return css;
  }

  /// 按配置 id 留的 [browserExtensionPopupDictionaryCssForView] 实例。
  final Map<int, RemotePopupDictionaryCss> _browserExtensionPopupCssByProfile =
      <int, RemotePopupDictionaryCss>{};

  /// 输入与 [cached] 完全相同就复用它（revision 不变），否则建新实例。
  static RemotePopupDictionaryCss _popupDictionaryCssReusing(
    RemotePopupDictionaryCss? cached, {
    required Map<String, String> styles,
    required String globalCss,
    required Map<String, String> customCss,
    required Map<String, String> displayNames,
    required ExtensionDictionaryFont font,
  }) {
    if (cached != null &&
        identical(cached.dictionaryStyles, styles) &&
        cached.globalDictCss == globalCss &&
        _sameStringMap(cached.customDictCss, customCss) &&
        _sameStringMap(cached.dictionaryDisplayNames, displayNames) &&
        identical(cached.dictionaryFontFaces, font.faces) &&
        cached.dictionaryFontCss == font.css) {
      return cached;
    }
    return RemotePopupDictionaryCss(
      dictionaryStyles: styles,
      globalDictCss: globalCss,
      customDictCss: customCss,
      dictionaryDisplayNames: displayNames,
      dictionaryFontFaces: font.faces,
      dictionaryFontCss: font.css,
      dictionaryLanguages: font.languages,
    );
  }

  static bool _sameStringMap(Map<String, String> a, Map<String, String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final MapEntry<String, String> e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  /// BUG-530：当前 app 主题（MD3 ColorScheme）的关键色 + 查词弹窗尺寸/列数/字号配置，作为
  /// CSS 变量喂给浏览器扩展的查词弹窗（经查词响应的 `theme` 字段下发，改主题/配置即生效，无需
  /// 重装扩展）。内容 content.js 把每一项 `setProperty` 到 `#entries-container` 上，popup.css
  /// 用 `var(...)` 消费：`--md-*` 上色、`--fushi-popup-max-width/height` 定弹窗盒、
  /// `--fushi-popup-zoom` 缩放内容字号、`--dict-columns` 决定词典多列布局。与 in-app 弹窗
  /// 注入的 md 变量 / --dict-columns / zoom 同源（dictionary_popup_webview / popup_settings_injection 一致）。
  ///
  /// [colorScheme] 是扩展「主题：跟随 / 浅色 / 深色」设置随查词请求体带来的显式明暗
  /// （`'dark'` / `'light'`，已由 `remoteLookupColorSchemeOf` 校验）；null = 跟随 app
  /// 当前明暗。用户覆盖色（[_overrideDictionaryColor]）不随它变，与 in-app 弹窗同律。
  Map<String, String> browserExtensionThemeColors(String? colorScheme) =>
      _browserExtensionThemeColorsFrom(colorScheme, (
        theme: themeNotifier,
        dictionaryColumns: popupDictionaryColumns,
        dictionaryFontSize: dictionaryFontSize,
        popupSize: extensionPopupEffectiveSize,
        swipeToClose: ReaderFushiSource.instance.enableSwipeToClose,
        wheelSpeed: popupWheelSpeed,
        instantScroll: popupInstantScroll,
        instantScrollWheelStep: popupInstantScrollWheelStep,
        displayPrefs: _activePopupDisplayPrefs,
        einkMode: einkMode,
      ));

  /// App 当前生效的查词弹窗显示偏好（与 popup_settings_injection 注入 in-app 弹窗的同一批
  /// 值同源），随 theme 下发给浏览器扩展（BUG-4935）。
  PopupDisplayPrefs get _activePopupDisplayPrefs => (
    dedupPitch: deduplicatePitchAccents,
    harmonicFrequency: harmonicFrequency,
    showExpressionTags: showExpressionTags,
    collapseDictionaries: collapseDictionaries,
    compactGlossaries: compactGlossaries,
    autoExpandRows: popupAutoExpandDictionaries,
    collapsedDictionaryNames: _popupCollapsedNamesOf(lookupViewDictionaries),
    expandedDictionaryNames: _popupExpandedNamesOf(lookupViewDictionaries),
    kanjiCollapsedDictionaryNames: popupKanjiCardNamesIn(
      lookupViewDictionaries,
      DictionaryCollapseState.collapsed,
    ),
    kanjiExpandedDictionaryNames: popupKanjiCardNamesIn(
      lookupViewDictionaries,
      DictionaryCollapseState.expanded,
    ),
  );

  /// 词典管理里逐本「折叠」/「展开」的词典名（BUG-2158 三态），与 in-app 弹窗注入的
  /// `collapsedDictionaryNames` / `expandedDictionaryNames` 同一判据（BUG-4935 扩展下发）。
  static List<String> _popupCollapsedNamesOf(List<Dictionary> dictionaries) =>
      dictionaries
          .where((Dictionary d) => d.isCollapsed(JapaneseLanguage.instance))
          .map((Dictionary d) => d.name)
          .toList(growable: false);

  static List<String> _popupExpandedNamesOf(List<Dictionary> dictionaries) =>
      dictionaries
          .where(
            (Dictionary d) => d.isExplicitlyExpanded(JapaneseLanguage.instance),
          )
          .map((Dictionary d) => d.name)
          .toList(growable: false);

  /// 反馈 biLEesNqWb：[browserExtensionThemeColors] 按浏览器扩展所选的**非激活**配置算
  /// ——主题、弹窗列数 / 字号 / 尺寸 / 滚动 / 滑动关闭 / 音调去重都取 [view]；墨水屏是设备
  /// 设置（不随配置走），视图里就是 live 值。
  Map<String, String> browserExtensionThemeColorsForView(
    ProfileSettingsView view,
    String? colorScheme,
  ) {
    final PreferencesRepository p = view.prefs;
    final ThemeNotifier theme = ThemeNotifier.profileView(
      themeNotifier,
      view.prefsMap,
    );
    return _browserExtensionThemeColorsFrom(colorScheme, (
      theme: theme,
      dictionaryColumns: popupDictionaryColumnsIn(p),
      dictionaryFontSize: p.dictionaryFontSize,
      popupSize: extensionPopupEffectiveSizeIn(p),
      swipeToClose: ReaderFushiSource.instance.enableSwipeToCloseIn(
        view.prefsMap,
      ),
      wheelSpeed: p.popupWheelSpeed,
      instantScroll: p.popupInstantScroll,
      instantScrollWheelStep: p.popupInstantScrollWheelStep,
      displayPrefs: (
        dedupPitch: p.deduplicatePitchAccents,
        harmonicFrequency: p.harmonicFrequency,
        showExpressionTags: p.showExpressionTags,
        collapseDictionaries: p.collapseDictionaries,
        compactGlossaries: p.compactGlossaries,
        autoExpandRows: p.popupAutoExpandDictionaries,
        collapsedDictionaryNames: _popupCollapsedNamesOf(view.dictionaries),
        expandedDictionaryNames: _popupExpandedNamesOf(view.dictionaries),
        kanjiCollapsedDictionaryNames: popupKanjiCardNamesIn(
          view.dictionaries,
          DictionaryCollapseState.collapsed,
        ),
        kanjiExpandedDictionaryNames: popupKanjiCardNamesIn(
          view.dictionaries,
          DictionaryCollapseState.expanded,
        ),
      ),
      einkMode: theme.einkMode,
    ));
  }

  Map<String, String> _browserExtensionThemeColorsFrom(
    String? colorScheme,
    _PopupAppearanceInputs inputs,
  ) {
    // 显式 'dark' / 'light' 优先；其它（null）跟随 app 当前明暗。
    final bool dark =
        colorScheme == 'dark' ||
        (colorScheme != 'light' && inputs.theme.isDarkMode);
    final ColorScheme s = inputs.theme.buildColorScheme(
      dark ? Brightness.dark : Brightness.light,
    );
    // 卡面底色跟随主题 scheme.surface（popupCardSurface 单一真源），
    // override 优先级不变。
    final Color bgColor = popupCardSurface(
      scheme: s,
      override: _overrideDictionaryColor,
    );
    // BUG-736：核心色/圆角/列数变量的取值统一来自 buildPopupThemeCssVars——与 in-app
    // 弹窗注入器（popup_settings_injection / dictionary_popup_webview）同一真源，
    // 根除「扩展漏抄一处、退化成灰高亮/白字/直角」的手抄漂移。
    // 注：--md-surface-container-high 沿用扩展侧历史行为，override 色一并顶掉它。
    final Map<String, String> vars = buildPopupThemeCssVars(
      scheme: s,
      backgroundColor: bgColor,
      surfaceContainerHigh: _overrideDictionaryColor ?? s.surfaceContainerHigh,
      dictionaryColumns: inputs.dictionaryColumns,
    );
    // BUG-688：浏览器浮动弹窗只跟「词典字号」，**不叠加** app 的「界面大小」(appUiScale)。
    // 叠加 appUiScale 会把弹窗放大到 1.5×+ → 浮在网页上盖住大半屏、需滚动条，且大 zoom 作用于
    // 嵌套容器时触发 Blink「CSS zoom + 振假名(rt)绝对定位错位」→ 假名与正文重叠（app 内缩放的
    // 是页面根 documentElement，无此问题；扩展只能缩放浮层嵌套容器）。要更大在词典字号设置里调。
    final double rawZoom = inputs.dictionaryFontSize / 16.0;
    final double zoom = (rawZoom.isFinite && rawZoom > 0)
        ? rawZoom.clamp(0.3, 8.0)
        : 1.0;
    return <String, String>{
      // BUG-688：content.css/popup.css 的正文色/底色直接读 --text-color / --background-color
      // （见 content.css `color: var(--text-color)` / `background-color: var(--background-color)`）。
      // 与 in-app _themeVariablesJs 一致地下发这两个核心变量；漏了它们会导致弹窗容器色回落到
      // data-theme 块的 #000/#fff 或宿主页继承（主题分裂：米卡 + 黑底 + 灰字）。
      '--text-color': vars['--text-color']!,
      '--background-color': vars['--background-color']!,
      // BUG-736：查到词的高亮色。漏发时 popup.css 回落到灰 rgba(160,160,160,0.4)，与 app
      // 内的主题主色高亮不一致（这是「扩展弹窗和 app 不一样」最扎眼的一处）。
      '--fushi-primary-highlight': vars['--fushi-primary-highlight']!,
      // BUG-736：卡片底色 alpha 合成用的 RGB 三元组（配 popup.css 的 --fushi-card-bg-alpha）。
      // 漏发时回落到纯白 255,255,255。
      '--fushi-card-bg-rgb': vars['--fushi-card-bg-rgb']!,
      // BUG-688：实际采用的明暗（扩展显式要求的，否则 app 当前的），content.js 据此把
      // #entries-container 的 data-theme 对齐本 map 的 --md-*（而非宿主网页
      // prefers-color-scheme），根除「data-theme 跟宿主页 / --md-* 跟 app」的分裂。
      '--fushi-color-scheme': dark ? 'dark' : 'light',
      '--md-surface-container-high': vars['--md-surface-container-high']!,
      '--md-surface-container': vars['--md-surface-container']!,
      '--md-on-surface': vars['--md-on-surface']!,
      '--md-on-surface-variant': vars['--md-on-surface-variant']!,
      '--md-outline-variant': vars['--md-outline-variant']!,
      '--md-primary': vars['--md-primary']!,
      // BUG-736：主色上的文字/图标色（popup.css `color: var(--md-on-primary,#fff)`）。
      '--md-on-primary': vars['--md-on-primary']!,
      // M3E 视觉层 / m3e-tokens.css 的色角色（与 in-app 注入同源，扩展对齐同一套令牌）。
      '--md-primary-container': vars['--md-primary-container']!,
      '--md-on-primary-container': vars['--md-on-primary-container']!,
      '--md-secondary-container': vars['--md-secondary-container']!,
      '--md-on-secondary-container': vars['--md-on-secondary-container']!,
      '--md-tertiary': vars['--md-tertiary']!,
      '--md-on-tertiary': vars['--md-on-tertiary']!,
      '--md-tertiary-container': vars['--md-tertiary-container']!,
      '--md-on-tertiary-container': vars['--md-on-tertiary-container']!,
      '--md-surface-container-low': vars['--md-surface-container-low']!,
      '--md-surface-container-highest': vars['--md-surface-container-highest']!,
      '--md-outline': vars['--md-outline']!,
      '--md-inverse-surface': vars['--md-inverse-surface']!,
      '--md-inverse-on-surface': vars['--md-inverse-on-surface']!,
      '--md-error': vars['--md-error']!,
      // 扩展「跟随 Fushi」镜像完整 ColorScheme（表面阶梯 / 反色 / 错误容器）以及生成它的种子、
      // 变体、纯黑开关：扩展页面与 app 逐色一致，另一明暗按同一算法派生（theme-palette.js）。
      // 只给扩展：in-app 弹窗不读这些键。
      '--md-surface': cssRgb(s.surface),
      '--md-surface-container-lowest': cssRgb(s.surfaceContainerLowest),
      '--md-inverse-primary': cssRgb(s.inversePrimary),
      '--md-secondary': cssRgb(s.secondary),
      '--md-on-secondary': cssRgb(s.onSecondary),
      '--md-on-error': cssRgb(s.onError),
      '--md-error-container': cssRgb(s.errorContainer),
      '--md-on-error-container': cssRgb(s.onErrorContainer),
      if (inputs.theme.activeSeedColor != null)
        '--fushi-theme-seed': cssRgb(inputs.theme.activeSeedColor!),
      '--fushi-theme-variant': inputs.theme.activeSchemeVariant.name,
      // 系统取色：方案直接由强调色 fromSeed 生成，不走自定义 / 预设的无彩度中性派生。
      '--fushi-theme-system': inputs.theme.appThemeKey == 'system-theme'
          ? '1'
          : '0',
      // Android 完整壁纸调色板不能从单一主色派生另一明暗；只按同源 identity
      // 复用已下发的准确镜像，换壁纸后淘汰另一明暗的旧缓存（HBK-AUDIT-030）。
      if (inputs.theme.activeSystemPaletteIdentity != null)
        '--fushi-theme-palette-id': inputs.theme.activeSystemPaletteIdentity!,
      '--fushi-theme-neutral': inputs.theme.activeCustomThemeNeutralDerived
          ? '1'
          : '0',
      '--fushi-pure-black': inputs.theme.pureBlackDark ? '1' : '0',
      // BUG-736：卡片圆角。漏发时 popup.css 回落到硬编码 10px，与 app 内用户设定的圆角
      // （FushiRadii.cardValue，经 buildPopupThemeCssVars）不一致。与两个 in-app 注入器同源。
      '--fushi-radius-card': vars['--fushi-radius-card']!,
      // 弹窗尺寸精细化：扩展弹窗默认跟随 app 内 popupMaxWidth/Height，用户显式
      // 解锁「浏览器扩展独立尺寸」后改用扩展自己的键（extensionPopupEffectiveSize）。
      '--fushi-popup-max-width': '${inputs.popupSize.width.round()}px',
      '--fushi-popup-max-height': '${inputs.popupSize.height.round()}px',
      '--fushi-popup-zoom': zoom.toStringAsFixed(4),
      '--dict-columns': '${inputs.dictionaryColumns}',
      // 「滑动关闭查词弹窗」偏好（enableSwipeToClose）下发给扩展 content.js：非 CSS 变量、
      // 仅 JS 消费（content.js 据此决定是否给浮动弹窗启用水平拖关手势）。走 theme 传输通道
      // 与 --fushi-color-scheme 同法（那个也被当 data-theme 而非 CSS 值消费）。值 '1'/'0'。
      '--fushi-swipe-close': inputs.swipeToClose ? '1' : '0',
      // BUG-1026：查词弹窗滚轮速度倍率下发给扩展 content.js（非 CSS 变量、仅 JS 消费）。
      // content.js fushiRender 读它设 window.__fushiPopupWheelSpeed（与 in-app 注入同名
      // 全局），popup.js 的 wheel factor 乘它。走 theme 通道与 --fushi-swipe-close 同法。
      '--fushi-wheel-speed': inputs.wheelSpeed.toStringAsFixed(3),
      // BUG-2284：墨水屏「瞬时滚动」下发给扩展 content.js（非 CSS 变量、仅 JS 消费）。
      // content.js fushiRender 读它设 window.__fushiPopupInstantScroll（与 in-app 注入
      // 同名全局），popup.js 的 wheel 监听据此改走固定步长瞬跳。值 '1'/'0'。
      '--fushi-instant-scroll': inputs.instantScroll ? '1' : '0',
      // 瞬时滚动的滚轮步长（占视口比例）同通道下发；content.js 设
      // window.__fushiPopupInstantScrollWheelStep。触摸半边扩展侧不挂监听，不下发。
      '--fushi-instant-scroll-wheel-step': inputs.instantScrollWheelStep
          .toStringAsFixed(3),
      // BUG-2397 / BUG-4935：弹窗显示偏好（音调去重、词频聚合、自动展开行数、折叠开关与
      // 逐本折叠 / 展开名单……）下发给扩展（非 CSS 变量、仅 JS 消费）。扩展弹窗与 in-app 弹窗
      // 跑同一份 popup.js，它读的这批 `window.*` 在 in-app 由 popup_settings_injection 注入，
      // 扩展侧只有这条通道；编码 / 解码各收口一处（buildPopupDisplayPrefsThemeVars ↔
      // dict-media.js applyFushiPopupDisplayPrefs）。
      ...buildPopupDisplayPrefsThemeVars(inputs.displayPrefs),
      // 浏览器扩展的唯一材质是液态玻璃（不再跟随 app 设计系统，用户 2026-10-04 拍板）；
      // 这条只剩墨水屏开关：墨水屏下发 '0'，content.js 让浮动弹窗保持不透明（非 CSS 变量、
      // 仅 content.js 消费）。
      '--fushi-glass': inputs.einkMode ? '0' : '1',
    };
  }

  double get customAppUiScale => themeNotifier.customAppUiScale;
  double get autoAppUiScale => themeNotifier.autoAppUiScale;
  double get appUiScale => themeNotifier.appUiScale;

  /// 查词弹窗独立缩放系数（偏好 `popup_ui_scale`，反馈 2jGkpD-iD6）。偏好还没装好
  /// （独立弹窗 entry point 首帧 / 测试替身没跑 initialise）时按默认 1.0——判据放在
  /// getter 自身，弹窗宿主不各自判空。
  double get popupUiScaleFactor =>
      _prefsRepo?.popupUiScale ?? kPopupUiScaleDefault;
  Future<void> setPopupUiScaleFactor(double factor) =>
      prefsRepo.setPopupUiScale(factor);

  /// 查词弹窗**内容与弹窗 Dart 侧元素**的生效缩放 = 界面大小 × 弹窗缩放系数。所有弹窗
  /// 宿主（内容 zoom 注入、顶栏按钮、`:popup` 进程）只从这里取，不各自乘一份。弹窗盒子
  /// 尺寸仍按 [appUiScale] 算（见 `lookup/popup_ui_scale.dart`）。
  double get popupUiScale => resolvePopupUiScale(
    appUiScale: appUiScale,
    popupScaleFactor: popupUiScaleFactor,
  );
  Future<void> setAppUiScale(double value) =>
      themeNotifier.setAppUiScale(value);
  double resolveAppUiScaleForViewport({
    required Size viewport,
    required TargetPlatform platform,
  }) => themeNotifier.resolveAppUiScaleForViewport(
    viewport: viewport,
    platform: platform,
  );

  bool get isDarkMode => themeNotifier.isDarkMode;

  Color get customThemeSeed => themeNotifier.customThemeSeed;
  Future<void> setCustomThemeSeed(Color c) =>
      themeNotifier.setCustomThemeSeed(c);

  bool get customThemeDark => themeNotifier.customThemeDark;
  Future<void> setCustomThemeDark(bool v) =>
      themeNotifier.setCustomThemeDark(v);

  // BUG-2187：阅读器等 ColorScheme 之外的消费者读「当前生效自定义主题」的角色色
  // 必须走这几个 getter（条目优先、扁平偏好兜底、非自定义 key 恒 null），
  // 不得再直接读下面的 legacy 扁平 getter。
  Color? get activeCustomThemeFontColor =>
      themeNotifier.activeCustomThemeFontColor;
  Color? get activeCustomThemeBackgroundColor =>
      themeNotifier.activeCustomThemeBackgroundColor;
  Color? get activeCustomThemeSelectionColor =>
      themeNotifier.activeCustomThemeSelectionColor;
  Color? get activeCustomThemeSelectionTextColor =>
      themeNotifier.activeCustomThemeSelectionTextColor;
  Color? get activeCustomThemeLinkColor =>
      themeNotifier.activeCustomThemeLinkColor;
  Color? get activeCustomThemeSurfaceColor =>
      themeNotifier.activeCustomThemeSurfaceColor;
  bool get activeCustomThemeNeutralDerived =>
      themeNotifier.activeCustomThemeNeutralDerived;

  Color? get customThemeFontColor => themeNotifier.customThemeFontColor;
  Future<void> setCustomThemeFontColor(Color? c) =>
      themeNotifier.setCustomThemeFontColor(c);

  Color? get customThemeBackgroundColor =>
      themeNotifier.customThemeBackgroundColor;
  Future<void> setCustomThemeBackgroundColor(Color? c) =>
      themeNotifier.setCustomThemeBackgroundColor(c);

  Color? get customThemeSelectionColor =>
      themeNotifier.customThemeSelectionColor;
  Future<void> setCustomThemeSelectionColor(Color? c) =>
      themeNotifier.setCustomThemeSelectionColor(c);

  Color? get customThemePrimaryColor => themeNotifier.customThemePrimaryColor;
  Future<void> setCustomThemePrimaryColor(Color? c) =>
      themeNotifier.setCustomThemePrimaryColor(c);

  Color? get customThemeSecondaryColor =>
      themeNotifier.customThemeSecondaryColor;
  Future<void> setCustomThemeSecondaryColor(Color? c) =>
      themeNotifier.setCustomThemeSecondaryColor(c);

  Color? get customThemeTertiaryColor => themeNotifier.customThemeTertiaryColor;
  Future<void> setCustomThemeTertiaryColor(Color? c) =>
      themeNotifier.setCustomThemeTertiaryColor(c);

  Color? get customThemeContainerColor =>
      themeNotifier.customThemeContainerColor;
  Future<void> setCustomThemeContainerColor(Color? c) =>
      themeNotifier.setCustomThemeContainerColor(c);

  Color? get customThemeSentenceAudioHighlightColor =>
      themeNotifier.customThemeSentenceAudioHighlightColor;
  Future<void> setCustomThemeSentenceAudioHighlightColor(Color? c) =>
      themeNotifier.setCustomThemeSentenceAudioHighlightColor(c);

  /// TODO-977: 全局音频高亮颜色（与阅读器主题解耦），委托 ThemeNotifier。
  Color? get audioHighlightColor => themeNotifier.audioHighlightColor;
  Future<void> setAudioHighlightColor(Color? c) =>
      themeNotifier.setAudioHighlightColor(c);

  Color? get customThemeLinkColor => themeNotifier.customThemeLinkColor;
  Future<void> setCustomThemeLinkColor(Color? c) =>
      themeNotifier.setCustomThemeLinkColor(c);

  // TODO-928: 委托层同步删 `brightnessMode` 参数（不再透传）。
  Future<void> applyCustomTheme({
    required Color seed,
    Color? fontColor,
    Color? backgroundColor,
    Color? selectionColor,
    Color? primaryColor,
    Color? secondaryColor,
    Color? tertiaryColor,
    Color? containerColor,
    Color? sentenceAudioHighlightColor,
    Color? linkColor,
  }) => themeNotifier.applyCustomTheme(
    seed: seed,
    fontColor: fontColor,
    backgroundColor: backgroundColor,
    selectionColor: selectionColor,
    primaryColor: primaryColor,
    secondaryColor: secondaryColor,
    tertiaryColor: tertiaryColor,
    containerColor: containerColor,
    sentenceAudioHighlightColor: sentenceAudioHighlightColor,
    linkColor: linkColor,
  );

  // targetLanguage getter 已删（2026-07-26，用户指令）：它恒返回
  // JapaneseLanguage.instance，是个假装可配置的间接层（语言选择从未有 UI，
  // en/zh 子类与 setter 已于 2026-06-05 删除）。日语专属功能（振假名/音高/
  // 字体/字幕语言码/helloWorld 预热等）现直接引用 JapaneseLanguage.instance。
  // 注意：查词流水线语言无关（18 语言变换表全量加载是有意设计），从不经过
  // 这个概念。守卫：test/models/target_language_removed_guard_test.dart。

  String get lastSelectedDeckName => prefsRepo.lastSelectedDeckName;

  /// Get the last selected dictionary format from persisted preferences.
  DictionaryFormat get lastSelectedDictionaryFormat {
    String firstDictionaryFormatName = dictionaryFormats.values.first.uniqueKey;
    String lastDictionaryFormatName = _getPref(
      'last_selected_dictionary_format',
      defaultValue: firstDictionaryFormatName,
    );

    return dictionaryFormats[lastDictionaryFormatName]!;
  }

  /// Get the current app locale from persisted preferences.
  /// Defaults to system locale if supported, otherwise en-US.
  Locale get appLocale {
    String? saved = _getPref('app_locale');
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

  String? get lastSelectedModel => prefsRepo.lastSelectedModel;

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
    await _setPref('app_locale', localeTag);
    LocaleSettings.setLocaleRaw(localeTag);
    // 语法说明译文表即时换掉：不重启的桌面端也要跟着变（BUG-2038）。
    await applyTransformDescriptionLocale(localeTag);
    if (isDesktopPlatform) {
      // 刮削资料语言默认跟随界面语言，而下载导入那条刮削链的配置在建管线时
      // 冻结（BUG-2454）：不重建，桌面端换完界面语言后新下载的作品仍按旧语言
      // 刮削，直到重启。移动端走下面的整 app 重启，不需要。
      await reloadVideoDownloadPipelineRuntime();
      notifyListeners();
      return;
    }
    if (platformServices.lifecycle.supportsRestart) {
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
    await _setPref('last_selected_dictionary_format', lastDictionaryFormatName);
  }

  Future<void> setLastSelectedModelName(String modelName) =>
      prefsRepo.setLastSelectedModelName(modelName);

  Future<void> setLastSelectedDeck(String deckName) =>
      prefsRepo.setLastSelectedDeck(deckName);

  int get currentHomeTabIndex => prefsRepo.currentHomeTabIndex;

  Future<void> setCurrentHomeTabIndex(int index) =>
      prefsRepo.setCurrentHomeTabIndex(index);

  /// 启动页模块（`null` = 默认，底栏第一个可见页），见
  /// [PreferencesRepository.startupModule]。
  ModuleId? get startupModule => prefsRepo.startupModule;

  Future<void> setStartupModule(ModuleId? module) =>
      prefsRepo.setStartupModule(module);

  /// 启用的 mpv 着色器（JSON 字符串数组；见 video_shader_manager.dart）。
  String get videoShadersEnabled => prefsRepo.videoShadersEnabled;

  Future<void> setVideoShadersEnabled(String json) =>
      prefsRepo.setVideoShadersEnabled(json);

  /// BUG-2032：随包 libmpv 是否编入 Lua（视频页探测后缓存；设置页据此说明）。
  MpvLuaCapability get videoMpvLuaCapability => prefsRepo.videoMpvLuaCapability;

  Future<void> setVideoMpvLuaCapability(MpvLuaCapability value) =>
      prefsRepo.setVideoMpvLuaCapability(value);

  /// 用户手动指定的本机 mpv 配置/着色器目录（空=自动）。
  String get videoMpvShaderDir => prefsRepo.videoMpvShaderDir;

  Future<void> setVideoMpvShaderDir(String dir) =>
      prefsRepo.setVideoMpvShaderDir(dir);

  /// 视频字幕模糊（听力沉浸）开关；默认关闭。TODO-840 Part B 起这是遮蔽模式三态的
  /// 历史 bool 投影（blur/hide 都为 true），精确三态读 [videoSubtitleObscureMode]。
  bool get videoSubtitleBlur => prefsRepo.videoSubtitleBlur;

  Future<void> setVideoSubtitleBlur(bool value) =>
      prefsRepo.setVideoSubtitleBlur(value);

  /// 视频字幕遮蔽模式三态（TODO-840 Part B）：不遮蔽 / 模糊 / 隐藏。委托 prefsRepo 的
  /// lazy 投影持久化（见 [PreferencesRepository.videoSubtitleObscureMode]）。
  VideoSubtitleObscureMode get videoSubtitleObscureMode =>
      prefsRepo.videoSubtitleObscureMode;

  Future<void> setVideoSubtitleObscureMode(VideoSubtitleObscureMode mode) =>
      prefsRepo.setVideoSubtitleObscureMode(mode);

  /// 视频**副字幕**遮蔽模式三态（TODO-1382，独立于主字幕）：不遮蔽 / 模糊 / 隐藏。
  /// 委托 prefsRepo 的 lazy 投影持久化（见
  /// [PreferencesRepository.videoSecondarySubtitleObscureMode]）。
  VideoSubtitleObscureMode get videoSecondarySubtitleObscureMode =>
      prefsRepo.videoSecondarySubtitleObscureMode;

  Future<void> setVideoSecondarySubtitleObscureMode(
    VideoSubtitleObscureMode mode,
  ) => prefsRepo.setVideoSecondarySubtitleObscureMode(mode);

  /// 遮蔽态「悬停 / 点击临时显形」总闸（默认开）：关掉后模糊 / 隐藏不再被悬停或点击
  /// 临时揭开。见 [PreferencesRepository.videoSubtitleObscureReveal]。
  bool get videoSubtitleObscureReveal => prefsRepo.videoSubtitleObscureReveal;

  Future<void> setVideoSubtitleObscureReveal(bool value) =>
      prefsRepo.setVideoSubtitleObscureReveal(value);

  /// 字幕遮布。见 [PreferencesRepository.videoSubtitleMask]。
  VideoSubtitleMaskConfig get videoSubtitleMask => prefsRepo.videoSubtitleMask;

  /// 字幕遮布配置的精确订阅。见 [PreferencesRepository.videoSubtitleMaskListenable]。
  ValueListenable<VideoSubtitleMaskConfig> get videoSubtitleMaskListenable =>
      prefsRepo.videoSubtitleMaskListenable;

  Future<void> setVideoSubtitleMask(VideoSubtitleMaskConfig value) =>
      prefsRepo.setVideoSubtitleMask(value);

  /// 副字幕的「临时显形」开关。见
  /// [PreferencesRepository.videoSecondarySubtitleObscureReveal]。
  bool get videoSecondarySubtitleObscureReveal =>
      prefsRepo.videoSecondarySubtitleObscureReveal;

  Future<void> setVideoSecondarySubtitleObscureReveal(bool value) =>
      prefsRepo.setVideoSecondarySubtitleObscureReveal(value);

  /// 显式全局广播（= 本 model 的 `notifyListeners`，对外可调用）。
  ///
  /// 给「写入方**刻意**不广播、但某个调用点确实需要全局刷新」的路径用：遮蔽模式两个
  /// setter 为了不让高频快捷键重建整个 app 而不广播（见
  /// [PreferencesRepository.setVideoSubtitleObscureMode]），从全局设置页改时由
  /// `setVideoSubtitleObscureModeDual` 显式补这一次。不要拿它当「顺手刷一下 UI」的
  /// 万能锤——每次调用都会重建所有 watch [appProvider] 的 widget。
  void notifyPreferencesChanged() => notifyListeners();

  /// 视频字幕列表自动滚动开关（TODO-613，落 Drift preferences，默认开）。
  bool get videoSubtitleListAutoScroll => prefsRepo.videoSubtitleListAutoScroll;

  Future<void> setVideoSubtitleListAutoScroll(bool value) =>
      prefsRepo.setVideoSubtitleListAutoScroll(value);

  /// 视频字幕列表「点字幕查词」开关（落 Drift preferences，默认开）。
  bool get videoSubtitleListTapLookup => prefsRepo.videoSubtitleListTapLookup;

  Future<void> setVideoSubtitleListTapLookup(bool value) =>
      prefsRepo.setVideoSubtitleListTapLookup(value);

  /// 视频字幕列表是否列出特效字幕（H7r4mf_z2n，默认 true）。
  bool get videoSubtitleListShowEffects =>
      prefsRepo.videoSubtitleListShowEffects;

  Future<void> setVideoSubtitleListShowEffects(bool value) =>
      prefsRepo.setVideoSubtitleListShowEffects(value);

  /// 视频字幕列表上次打开的页签名（xlzGuK5YmD，`VideoSubtitleListFilter.name`）。
  String get videoSubtitleListFilter => prefsRepo.videoSubtitleListFilter;

  Future<void> setVideoSubtitleListFilter(String value) =>
      prefsRepo.setVideoSubtitleListFilter(value);

  /// 视频字幕列表行字号档位（BUG-878，落 Drift preferences，默认 1=1.0x）。
  int get videoSubtitleListFontScaleIndex =>
      prefsRepo.videoSubtitleListFontScaleIndex;

  Future<void> setVideoSubtitleListFontScaleIndex(int value) =>
      prefsRepo.setVideoSubtitleListFontScaleIndex(value);

  /// 视频字幕列表面板宽度（逻辑像素，BUG-877，落 Drift preferences，0=跟随自适应）。
  double get videoSubtitleListWidth => prefsRepo.videoSubtitleListWidth;

  Future<void> setVideoSubtitleListWidth(double value) =>
      prefsRepo.setVideoSubtitleListWidth(value);

  /// 播放列表自动连播开关（TODO-639，落 Drift preferences，默认开）。
  bool get videoAutoPlayNext => prefsRepo.videoAutoPlayNext;

  Future<void> setVideoAutoPlayNext(bool value) =>
      prefsRepo.setVideoAutoPlayNext(value);

  /// 视频断点续播模式（video_resume.dart）：只影响之后的打开，不打断当前播放。
  VideoResumeMode get videoResumeMode => prefsRepo.videoResumeMode;

  Future<void> setVideoResumeMode(VideoResumeMode value) async {
    await prefsRepo.setVideoResumeMode(value);
    notifyListeners();
  }

  /// 合集自动连播的选集顺序（拍板台 QHbRRctQdW，落 Drift preferences，默认顺序）。
  VideoPlaylistOrder get videoPlaylistOrder => prefsRepo.videoPlaylistOrder;

  Future<void> setVideoPlaylistOrder(VideoPlaylistOrder order) =>
      prefsRepo.setVideoPlaylistOrder(order);

  /// 原盘会话三项（落 Drift preferences，默认都开）：桌面自动全屏 / 启动动画 /
  /// 详情页主按钮默认进菜单。
  bool get videoDiscAutoFullscreen => prefsRepo.videoDiscAutoFullscreen;

  Future<void> setVideoDiscAutoFullscreen(bool value) =>
      prefsRepo.setVideoDiscAutoFullscreen(value);

  bool get videoDiscLaunchAnimation => prefsRepo.videoDiscLaunchAnimation;

  /// 作品图谱 L2：OP / ED 自动跳过（落 Drift preferences）。
  bool get videoThemeSongAutoSkip => prefsRepo.videoThemeSongAutoSkip;

  Future<void> setVideoThemeSongAutoSkip(bool value) =>
      prefsRepo.setVideoThemeSongAutoSkip(value);

  Future<void> setVideoDiscLaunchAnimation(bool value) =>
      prefsRepo.setVideoDiscLaunchAnimation(value);

  bool get videoDiscOpenMenuByDefault => prefsRepo.videoDiscOpenMenuByDefault;

  Future<void> setVideoDiscOpenMenuByDefault(bool value) =>
      prefsRepo.setVideoDiscOpenMenuByDefault(value);

  /// 底部细进度条开关（落 Drift preferences，默认关）：控制条淡出后在视频最下方
  /// 留一条主题色细线。小窗档恒显、不受它管，见 `videoSlimProgressBarVisible`。
  bool get videoSlimProgressBar => prefsRepo.videoSlimProgressBar;

  Future<void> setVideoSlimProgressBar(bool value) =>
      prefsRepo.setVideoSlimProgressBar(value);

  /// 「跳转记录」顶栏图标自动隐藏秒数（0 = 不自动隐藏，默认）。
  int get jumpHistoryAutoHideSeconds => prefsRepo.jumpHistoryAutoHideSeconds;

  Future<void> setJumpHistoryAutoHideSeconds(int value) =>
      prefsRepo.setJumpHistoryAutoHideSeconds(value);

  /// 「跳转记录」顶栏返回 / 前进图标开关（默认开；关掉照样记录）。
  bool get jumpHistoryToolbar => prefsRepo.jumpHistoryToolbar;

  Future<void> setJumpHistoryToolbar(bool value) =>
      prefsRepo.setJumpHistoryToolbar(value);

  /// 「跳转记录」进度条刻度开关（默认开）。
  bool get jumpHistoryProgressMarks => prefsRepo.jumpHistoryProgressMarks;

  Future<void> setJumpHistoryProgressMarks(bool value) =>
      prefsRepo.setJumpHistoryProgressMarks(value);

  /// 播放器底栏时间显示剩余时长（默认关，点按底栏时间切换）。
  bool get videoTimeDisplayRemaining => prefsRepo.videoTimeDisplayRemaining;

  Future<void> setVideoTimeDisplayRemaining(bool value) =>
      prefsRepo.setVideoTimeDisplayRemaining(value);

  /// 自动下载的外挂字幕按视频内嵌字幕轨对时间轴（默认开）。
  bool get subtitleReferenceSyncEnabled =>
      prefsRepo.subtitleReferenceSyncEnabled;

  Future<void> setSubtitleReferenceSyncEnabled(bool value) =>
      prefsRepo.setSubtitleReferenceSyncEnabled(value);

  /// 各自动下载路径共用的对齐钩子（开关每次调用现读，见
  /// [gatedAutomaticSubtitleAligner]）。
  late final AutomaticSubtitleAligner alignDownloadedSubtitle =
      gatedAutomaticSubtitleAligner(
        () => isPreferencesReady && prefsRepo.subtitleReferenceSyncEnabled,
      );

  /// 视频条目自动刮削开关（落 Drift preferences，默认开）。
  bool get videoAutoScrape => prefsRepo.videoAutoScrape;

  Future<void> setVideoAutoScrape(bool value) =>
      prefsRepo.setVideoAutoScrape(value);

  /// 库内自动补刮总闸（落 Drift preferences，默认开）。为什么它不能和
  /// [videoAutoScrape] 合成一个键，见 PreferencesRepository 里的说明。
  bool get videoLibraryAutoBackfillScrape =>
      prefsRepo.videoLibraryAutoBackfillScrape;

  Future<void> setVideoLibraryAutoBackfillScrape(bool value) =>
      prefsRepo.setVideoLibraryAutoBackfillScrape(value);

  bool get videoDanmakuEnabled => prefsRepo.videoDanmakuEnabled;

  Future<void> setVideoDanmakuEnabled(bool value) =>
      prefsRepo.setVideoDanmakuEnabled(value);

  bool get videoDanmakuOnlineEnabled => prefsRepo.videoDanmakuOnlineEnabled;

  Future<void> setVideoDanmakuOnlineEnabled(bool value) =>
      prefsRepo.setVideoDanmakuOnlineEnabled(value);

  int get videoDanmakuMaxActive => prefsRepo.videoDanmakuMaxActive;

  Future<void> setVideoDanmakuMaxActive(int value) =>
      prefsRepo.setVideoDanmakuMaxActive(value);

  /// Dandanplay 弹幕来源配置（自建服务器地址 + 可选 API 凭据）。
  DandanplayConfig get videoDanmakuConfig => prefsRepo.videoDanmakuConfig;

  Future<void> setVideoDanmakuConfig(DandanplayConfig config) =>
      prefsRepo.setVideoDanmakuConfig(config);

  int? getVideoDanmakuEpisodeId(String bookUid) =>
      prefsRepo.getVideoDanmakuEpisodeId(bookUid);

  Future<void> setVideoDanmakuEpisodeId(String bookUid, int episodeId) =>
      prefsRepo.setVideoDanmakuEpisodeId(bookUid, episodeId);

  /// 弹幕样式（字号/不透明度/速度/显示区域，TODO-1376）。
  VideoDanmakuStyle get videoDanmakuStyle => prefsRepo.videoDanmakuStyle;

  Future<void> setVideoDanmakuStyle(VideoDanmakuStyle style) =>
      prefsRepo.setVideoDanmakuStyle(style);

  /// 弹幕屏蔽规则原始多行文本（每行一条，`/pattern/` 为正则，TODO-1376）。
  String get videoDanmakuBlockRulesText => prefsRepo.videoDanmakuBlockRulesText;

  Future<void> setVideoDanmakuBlockRulesText(String value) =>
      prefsRepo.setVideoDanmakuBlockRulesText(value);

  /// 桌面视频页按视频原始比例锁定原生窗口；默认开启。
  bool get videoLockWindowAspectRatio => prefsRepo.videoLockWindowAspectRatio;

  Future<void> setVideoLockWindowAspectRatio(bool value) =>
      prefsRepo.setVideoLockWindowAspectRatio(value);

  /// 手机 / 平板进入视频时的方向（拍板台 P9AS-fvjJh，`VideoEntryOrientation` 落库值）。
  String get videoEntryOrientation => prefsRepo.videoEntryOrientation;

  Future<void> setVideoEntryOrientation(String value) =>
      prefsRepo.setVideoEntryOrientation(value);

  /// 手机竖屏看横版视频时用学习版式（视频在上、当前句 + 字幕列表在下），默认开。
  bool get videoPortraitSubtitleList => prefsRepo.videoPortraitSubtitleList;

  Future<void> setVideoPortraitSubtitleList(bool value) =>
      prefsRepo.setVideoPortraitSubtitleList(value);

  /// YouTube 直播回放带聊天回放时开始播放就打开聊天栏，默认关（拍板台 zTedU_pOQF）。
  bool get videoLiveChatAutoOpen => prefsRepo.videoLiveChatAutoOpen;

  Future<void> setVideoLiveChatAutoOpen(bool value) =>
      prefsRepo.setVideoLiveChatAutoOpen(value);

  /// 聊天栏显示发送者，默认开（拍板台 zTedU_pOQF）。
  bool get videoLiveChatShowAuthor => prefsRepo.videoLiveChatShowAuthor;

  Future<void> setVideoLiveChatShowAuthor(bool value) =>
      prefsRepo.setVideoLiveChatShowAuthor(value);

  /// 手机 / 平板切出 app 或锁屏后视频声音继续播，默认关（拍板台 42UUu_kcwD）。
  bool get videoBackgroundPlay => prefsRepo.videoBackgroundPlay;

  Future<void> setVideoBackgroundPlay(bool value) =>
      prefsRepo.setVideoBackgroundPlay(value);

  /// 记住每部作品上次手动转到的方向，默认关。
  bool get videoRememberOrientation => prefsRepo.videoRememberOrientation;

  Future<void> setVideoRememberOrientation(bool value) =>
      prefsRepo.setVideoRememberOrientation(value);

  /// 某部作品记住的方向（`landscape` / `portrait`，空串 = 没记过）。
  String videoOrientationForWork(String bookUid) =>
      prefsRepo.videoOrientationForWork(bookUid);

  Future<void> setVideoOrientationForWork(String bookUid, String value) =>
      prefsRepo.setVideoOrientationForWork(bookUid, value);

  /// YouTube 显式画质目标高度（0=自动；非 0 起播即选 ≤目标 的最高档，可达 1440p/4K）。
  int get youtubeQualityTargetHeight => prefsRepo.youtubeQualityTargetHeight;

  Future<void> setYoutubeQualityTargetHeight(int height) =>
      prefsRepo.setYoutubeQualityTargetHeight(height);

  /// [youtubeQualityTargetHeight] 的解析器形参形态（0 → null=默认策略）。
  int? get youtubeQualityTargetHeightOrNull {
    final int h = youtubeQualityTargetHeight;
    return h > 0 ? h : null;
  }

  /// 视频画面缩放/比例模式（窗口+全屏 Video fit；默认 cover=保持比例占满无黑边）。
  VideoFitMode get videoFitMode => prefsRepo.videoFitMode;

  Future<void> setVideoFitMode(VideoFitMode mode) =>
      prefsRepo.setVideoFitMode(mode);

  /// Windows HDR 直通 / 10-bit 输出模式（见 `video_hdr_output.dart`）。
  VideoHdrOutputMode get videoHdrOutputMode => prefsRepo.videoHdrOutputMode;

  Future<void> setVideoHdrOutputMode(VideoHdrOutputMode mode) =>
      prefsRepo.setVideoHdrOutputMode(mode);

  String get videoAsbplayerConfig => prefsRepo.videoAsbplayerConfig;

  Future<void> setVideoAsbplayerConfig(String json) =>
      prefsRepo.setVideoAsbplayerConfig(json);

  /// 视频控制按钮 9-槽位布局（TODO-274/312 phase 2，持久化键沿用旧三档时期键名，v1 自动迁移）。
  VideoControlLayout get videoControlLayout => prefsRepo.videoControlLayout;

  Future<void> setVideoControlLayout(VideoControlLayout layout) =>
      prefsRepo.setVideoControlLayout(layout);

  /// 阅读器顶栏 / 底栏按钮布局（ReaderControlLayout，2026-09-13）。
  ReaderControlLayout get readerControlLayout => prefsRepo.readerControlLayout;

  Future<void> setReaderControlLayout(ReaderControlLayout layout) =>
      prefsRepo.setReaderControlLayout(layout);

  /// 窄窗（手机竖屏）按钮布局；没存过时沿用存量宽窗自定义（见 prefsRepo）。
  ReaderControlLayout get readerCompactControlLayout =>
      prefsRepo.readerCompactControlLayout;

  Future<void> setReaderCompactControlLayout(ReaderControlLayout layout) =>
      prefsRepo.setReaderCompactControlLayout(layout);

  /// 按窗口宽度取当前生效的按钮布局（< [kReaderControlCompactWidth] 用窄窗那份）。
  ReaderControlLayout readerControlLayoutFor({required bool compact}) =>
      compact ? readerCompactControlLayout : readerControlLayout;

  /// 阅读器工具栏样式：`floating`（默认）/ `docked`。
  String get readerToolbarStyle => prefsRepo.readerToolbarStyle;

  Future<void> setReaderToolbarStyle(String style) =>
      prefsRepo.setReaderToolbarStyle(style);

  /// 视频「快捷键 1..4」自定义动作按钮的绑定（槽位 → 视频动作）。
  VideoCustomActionBindings get videoCustomActionBindings =>
      prefsRepo.videoCustomActionBindings;

  Future<void> setVideoCustomActionBindings(
    VideoCustomActionBindings bindings,
  ) => prefsRepo.setVideoCustomActionBindings(bindings);

  /// 视频字幕外观（JSON；见 VideoSubtitleStyle）。
  String get videoSubtitleStyle => prefsRepo.videoSubtitleStyle;

  Future<void> setVideoSubtitleStyle(String json) =>
      prefsRepo.setVideoSubtitleStyle(json);

  /// 是否尊重 .ass 字幕自带样式（TODO-1105；默认 true）。
  bool get videoRespectAssStyle => prefsRepo.videoRespectAssStyle;

  /// 主 / 副字幕轨默认语言偏好原文（反馈 Fz9HXThdSW）。
  String get videoSubtitlePreferredLanguages =>
      prefsRepo.videoSubtitlePreferredLanguages;
  Future<void> setVideoSubtitlePreferredLanguages(String value) =>
      prefsRepo.setVideoSubtitlePreferredLanguages(value);
  String get videoSecondarySubtitlePreferredLanguages =>
      prefsRepo.videoSecondarySubtitlePreferredLanguages;
  Future<void> setVideoSecondarySubtitlePreferredLanguages(String value) =>
      prefsRepo.setVideoSecondarySubtitlePreferredLanguages(value);

  Future<void> setVideoRespectAssStyle(bool value) =>
      prefsRepo.setVideoRespectAssStyle(value);

  /// 视频 mpv 配置（JSON；见 VideoMpvConfig）。
  String get videoMpvConfig => prefsRepo.videoMpvConfig;

  Future<void> setVideoMpvConfig(String json) =>
      prefsRepo.setVideoMpvConfig(json);

  VideoImmersiveMode get videoImmersiveMode => prefsRepo.videoImmersiveMode;

  Future<void> setVideoImmersiveMode(VideoImmersiveMode mode) =>
      prefsRepo.setVideoImmersiveMode(mode);

  /// 沉浸锁定 + 字幕遮蔽中点画面显示当前句（默认开）。
  bool get videoImmersiveTapReveal => prefsRepo.videoImmersiveTapReveal;

  Future<void> setVideoImmersiveTapReveal(bool value) =>
      prefsRepo.setVideoImmersiveTapReveal(value);

  /// 沉浸布局存值（JSON，空串 = 没改过）。播放页存原值、按自己的当前普通布局派生。
  String get videoImmersiveControlLayoutJson =>
      prefsRepo.videoImmersiveControlLayoutJson;

  /// 沉浸布局：没改过时按当前普通布局派生（锁按钮跟着普通布局走）。
  VideoImmersiveControlLayout get videoImmersiveControlLayout =>
      VideoImmersiveControlLayout.decode(
        prefsRepo.videoImmersiveControlLayoutJson,
        base: videoControlLayout,
      );

  /// 落盘沉浸布局；null = 恢复默认（清空存值，回到派生）。
  Future<void> setVideoImmersiveControlLayout(
    VideoImmersiveControlLayout? layout,
  ) => prefsRepo.setVideoImmersiveControlLayoutJson(layout?.encode() ?? '');

  /// 截图去向（对话框 / 剪贴板 / 指定目录）与目录路径。
  VideoScreenshotDestination get videoScreenshotDestination =>
      prefsRepo.videoScreenshotDestination;

  Future<void> setVideoScreenshotDestination(
    VideoScreenshotDestination destination,
  ) => prefsRepo.setVideoScreenshotDestination(destination);

  String get videoScreenshotDirectory => prefsRepo.videoScreenshotDirectory;

  Future<void> setVideoScreenshotDirectory(String path) =>
      prefsRepo.setVideoScreenshotDirectory(path);

  /// 片段导出的视频目标码率（kbps）；0 = 跟随源（不为改码率而重编码）。
  int get videoClipExportVideoBitrateKbps =>
      prefsRepo.videoClipExportVideoBitrateKbps;

  Future<void> setVideoClipExportVideoBitrateKbps(int kbps) =>
      prefsRepo.setVideoClipExportVideoBitrateKbps(kbps);

  /// Jimaku API key（自动获取日语字幕）。
  String get jimakuApiKey => prefsRepo.jimakuApiKey;

  /// 值没变直接返回：字幕搜索 / 合集面板在「输入框与面板打开时的 key 不同」时每次
  /// 搜索都会调到这里（面板的初始 key 不随保存刷新），按原值重建一遍下载管线运行时
  /// 与查字幕 registry 纯属浪费（BUG-4973）。
  Future<void> setJimakuApiKey(String key) async {
    if (key == prefsRepo.jimakuApiKey) return;
    await prefsRepo.setJimakuApiKey(key);
    await reloadVideoDownloadPipelineRuntime();
  }

  /// Jimaku 是否参与字幕搜索。默认启用（见
  /// [PreferencesRepository.jimakuEnabled]），与 key 组成双门控。
  bool get jimakuEnabled => _prefsRepo?.jimakuEnabled ?? true;

  Future<void> setJimakuEnabled(bool value) async {
    await prefsRepo.setJimakuEnabled(value);
    await reloadVideoDownloadPipelineRuntime();
  }

  /// Jimaku 默认字幕语言（`''` = 不限）。见
  /// [PreferencesRepository.jimakuDefaultLanguage]。
  ///
  /// 走 `_prefsRepo?`：几处消费者在 `initState` 里读，偏好仓库尚未就绪（启动早期）
  /// 时应回退「不限」，而不是崩在一个纯锦上添花的默认值上。
  String get jimakuDefaultLanguage => _prefsRepo?.jimakuDefaultLanguage ?? '';

  /// 默认内容语言（`''` = 未设置）。见 [PreferencesRepository.defaultContentLanguage]；
  /// 与 [jimakuDefaultLanguage] 同理走 `_prefsRepo?`，偏好未就绪时不表态。
  @override
  String get defaultContentLanguage => _prefsRepo?.defaultContentLanguage ?? '';

  Future<void> setJimakuDefaultLanguage(String langCode) async {
    await prefsRepo.setJimakuDefaultLanguage(langCode);
    await reloadVideoDownloadPipelineRuntime();
  }

  /// 刮削后自动为缺字幕的视频补字幕（默认开）。见
  /// [PreferencesRepository.videoSubtitleBackfillAfterScrape]。
  bool get videoSubtitleBackfillAfterScrape =>
      _prefsRepo?.videoSubtitleBackfillAfterScrape ?? true;

  Future<void> setVideoSubtitleBackfillAfterScrape(bool enabled) async {
    await prefsRepo.setVideoSubtitleBackfillAfterScrape(enabled);
    notifyListeners();
  }

  /// 远端视频导入 / 重定时的字幕自动上传 host 并设为默认（默认开）。见
  /// [PreferencesRepository.videoSubtitleAutoUploadToHost]。
  bool get videoSubtitleAutoUploadToHost =>
      _prefsRepo?.videoSubtitleAutoUploadToHost ?? true;

  Future<void> setVideoSubtitleAutoUploadToHost(bool enabled) async {
    await prefsRepo.setVideoSubtitleAutoUploadToHost(enabled);
    notifyListeners();
  }

  /// AJATT 字幕库开关，见 [PreferencesRepository.videoSubtitleAjattEnabled]。
  bool get videoSubtitleAjattEnabled =>
      _prefsRepo?.videoSubtitleAjattEnabled ?? true;

  /// 与 [setJimakuEnabled] 同范式：落 pref 后重建下载流水线运行时（字幕 registry
  /// 按开关注册 provider），不重启即生效。
  Future<void> setVideoSubtitleAjattEnabled(bool enabled) async {
    await prefsRepo.setVideoSubtitleAjattEnabled(enabled);
    await reloadVideoDownloadPipelineRuntime();
  }

  /// 楽天ブックス书籍检索凭据（书籍刮削弹窗 / 控制通道据此决定楽天源是否可用）。
  RakutenBooksCredentials get bookScrapeRakutenCredentials =>
      RakutenBooksCredentials(
        applicationId: prefsRepo.bookScrapeRakutenApplicationId,
        accessKey: prefsRepo.bookScrapeRakutenAccessKey,
      );

  /// SubDL API key，见 [PreferencesRepository.videoSubtitleSubdlApiKey]。
  String get videoSubtitleSubdlApiKey =>
      _prefsRepo?.videoSubtitleSubdlApiKey ?? '';

  /// 与 [setJimakuApiKey] 同范式：落 pref 后重建下载流水线运行时。
  Future<void> setVideoSubtitleSubdlApiKey(String key) async {
    await prefsRepo.setVideoSubtitleSubdlApiKey(key);
    await reloadVideoDownloadPipelineRuntime();
  }

  /// SubDL 开关，见 [PreferencesRepository.videoSubtitleSubdlEnabled]。
  bool get videoSubtitleSubdlEnabled =>
      _prefsRepo?.videoSubtitleSubdlEnabled ?? true;

  Future<void> setVideoSubtitleSubdlEnabled(bool enabled) async {
    await prefsRepo.setVideoSubtitleSubdlEnabled(enabled);
    await reloadVideoDownloadPipelineRuntime();
  }

  /// 默认字幕语言归一成语言选择器用的 `String?`（`''`/空白 → null = 不限）。
  /// 三个 Jimaku 界面（字幕对话框 / 番剧下载 / 批量匹配）共用同一兜底。
  ///
  String? get jimakuDefaultLanguageOrNull {
    final String code = jimakuDefaultLanguage.trim();
    return code.isEmpty ? null : code;
  }

  /// qBittorrent WebUI 连接配置（番剧下载）；null = 未配置未启用。
  ///
  /// prefs 还没接上时返回 null 而不是让 [prefsRepo] 的 `!` 抛：本 getter 的契约本来
  /// 就是「null = 未配置」，而「还没读到偏好」正是未配置的一种。判据必须放在这一层
  /// 而不是调用方（如 `torrentBackendReady`）——**覆盖了本 getter 的子类根本不经
  /// prefs**，在调用方判会把它们一起误判成未就绪（实测打翻 6 条下载弹窗用例）。
  ///
  /// 起因：下载弹窗的批量多选把 `torrentBackendReady` 拉上了 **build 路径**（每个
  /// 任务条目算一次 pauseCapable），build 里抛异常等于整块界面炸掉。
  QbConnectionConfig? get qbConnectionConfig =>
      isPreferencesReady ? prefsRepo.qbConnectionConfig : null;

  Future<void> setQbConnectionConfig(QbConnectionConfig? config) async {
    await prefsRepo.setQbConnectionConfig(config);
    // 内置引擎资源限制即时生效（用户在设置里改限速/连接数后不必重启）。
    _applyEmbeddedTorrentLimits(config);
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

  /// 把配置里的内置引擎资源限制应用到常驻宿主（宿主不存在则 no-op）。
  ///
  /// BUG-3577：宿主在专用工作 isolate 里，这里只是按序投递命令（工作 isolate
  /// 逐条执行，先后依赖照旧成立），不等回执、不碰 FFI。投递一律走
  /// [EmbeddedTorrentHostClient.post]：工作 isolate 抛错 / 已关时错误进日志，
  /// 不变成 zone 未处理异步错误。
  void _applyEmbeddedTorrentLimits(QbConnectionConfig? config) {
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (host == null) return;
    // 限速 / 内存预算 / 会话级设置 / 反吸血 / 上传策略：与无头服务端共用同一份
    // 下发序列（BUG-5160），见 [EmbeddedTorrentHostClient.postConfig]。
    host.postConfig(effectiveTorrentConfig(config));
    // P2P 代理（默认直连；用户在系统设置里单独开启才跟全局代理）。
    _applyEmbeddedTorrentProxy();
  }

  /// 番剧下载：计划存储（选种对话框写计划/暂存字幕，与完成监听服务共用同一实例）。
  AnimeDownloadPlanStore? _animeDownloadPlanStore;
  AnimeDownloadPlanStore? get animeDownloadPlanStore => _animeDownloadPlanStore;

  /// 番剧下载：qb 完成监听 + 自动入库服务（app 生命周期常驻；未配置时每 tick 空转）。
  ///
  /// 服务的 tick 会写这一代的库、导入器握着这一代的连接：随这一代停下并丢弃，下一代的
  /// [startAnimeDownloadService] 重新建（重试开库之后下载中心照常启动）。
  late final OwnedSlot<AnimeDownloadService> _animeDownloadServiceSlot =
      OwnedSlot<AnimeDownloadService>(
        'animeDownloadService',
        (AnimeDownloadService service) => service.stop(),
      );
  AnimeDownloadService? get _animeDownloadService =>
      _animeDownloadServiceSlot.valueOrNull;
  AnimeDownloadService? get animeDownloadService => _animeDownloadService;

  AnimeDownloadSubscriptionStore? _animeDownloadSubscriptionStore;
  @override
  AnimeDownloadSubscriptionStore? get animeDownloadSubscriptionStore =>
      _animeDownloadSubscriptionStore;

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
          serviceFor: onlineMangaLibraryService,
          onChapterDownloaded: _autoOcrDownloadedMangaChapter,
          mokuroDownloader: () => MokuroMoeVolumeDownloader(
            client: MokuroMoeClient(baseUrl: mangaOnlineCatalogBaseUrl),
          ),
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
  Future<void> startMangaDownloads() => mangaDownloadService.start();

  /// `auto_ocr` 的完成钩子：解析引擎并经注册表排整卷 OCR。
  ///
  /// 引擎装配（`MangaOcrWizardEngines.resolve`）要一个能拿到 `ProviderContainer`
  /// 的 context——注册表和 OCR 服务都是 Riverpod 单例。这里用全局 [navigatorKey]
  /// 的 context；拿不到（app 还没起完 / 正在拆栈）就跳过并记日志，下载本身不受
  /// 影响。**刻意不 await 排队**：同书上一章还在识别时 `enqueue` 要等它结束，
  /// 让下载 worker 卡在这里等一个几分钟的 OCR 毫无道理。
  Future<void> _autoOcrDownloadedMangaChapter(
    MangaDownloadedChapter chapter,
  ) async {
    final BuildContext? context = navigatorKey.currentContext;
    if (context == null) {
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
    final MangaOcrWizardEngines engines = MangaOcrWizardEngines.resolve(
      context: context,
      db: database,
    );
    unawaited(
      runAutoMangaOcrForDownloadedChapter(
        chapter: chapter,
        engines: engines,
        registry: container.read(mangaOcrJobRegistryProvider),
        preference: MangaOcrEnginePreferenceKey.fromKey(
          mangaOcrEnginePreference,
        ),
        lensLanguage: mangaOcrLensLanguage,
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
  /// 几十次），转发成 AppModel 的全局通知会让每个 `ref.watch(appProvider)` 的页面
  /// 跟着重建。消费方走 [videoSpecsProvider] 单独订阅，重建面收敛到卡片子树。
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

  /// Mihon 扩展生态宿主（Android 原生 / Windows、macOS 内置 Java sidecar）。
  ///
  /// 与 mokuro 下载队列一样按首次访问懒建：普通书架和 Mokuro 浏览不会启动 JVM，
  /// 只有进入漫画源/漫画扩展/来源设置才读取扩展数据库；桌面 runtime 又会等到
  /// 第一次真正调用扩展时才启动 M-Extension-Server。
  ///
  /// manager 握着这一代的连接（三张扩展表的读写全走它）：随这一代销毁，下一代按新连接
  /// 懒建；共用的运行时（[_sharedMihonRuntime]）是进程级的，不跟着换。
  late final OwnedSlot<MihonManager> _mihonManagerSlot =
      OwnedSlot<MihonManager>(
        'mihonManager',
        (MihonManager manager) => manager.dispose(),
      );
  MihonManager? get _mihonManager => _mihonManagerSlot.valueOrNull;
  MihonManager get mihonManager {
    _onlineSourcesTouched = true;
    return _mihonManagerOf(MihonMediaKind.manga);
  }

  /// [kind] 这个生态的 manager：没有就在当前这一代上建一个并登记。
  MihonManager _mihonManagerOf(MihonMediaKind kind) => switch (kind) {
    MihonMediaKind.manga => _mihonManagerSlot,
    MihonMediaKind.anime => _animeMihonManagerSlot,
  }.obtain(_ownerScope, () => _createMihonManager(kind));

  /// 视频（Aniyomi）扩展的 manager：与 [mihonManager] 共用同一个运行时，只是
  /// 三张扩展表按 `media_kind` 分片、默认仓库不同、根目录不同（`mihon_anime/`，
  /// 扩展 APK / 暂存 / 封面缓存各自独立，删一边的缓存不波及另一边）。
  late final OwnedSlot<MihonManager> _animeMihonManagerSlot =
      OwnedSlot<MihonManager>(
        'animeMihonManager',
        (MihonManager manager) => manager.dispose(),
      );
  MihonManager? get _animeMihonManager => _animeMihonManagerSlot.valueOrNull;
  MihonManager get animeMihonManager {
    _onlineSourcesTouched = true;
    return _mihonManagerOf(MihonMediaKind.anime);
  }

  /// 视频收藏「跳回原处」解析器（`resolveFavoriteVideoOrigin`）的真实来源：收藏夹 /
  /// 首页「收藏句子」与手机遥控跳收藏（原生 / 网页播放页）共用这一处装配。在线源的
  /// 扩展 manager 只在解析器过了 [isVideoOnlineSourcesAvailable] 门、真要重建在线集
  /// 时才取（门外取会在 iOS / 没有 Mihon 宿主的平台上起宿主）；字幕语言与在线作品页
  /// 同一条链；[cache] 是库页的远端清单缓存。
  FavoriteVideoOriginSources favoriteVideoOriginSources({
    RemoteLibraryCache? cache,
  }) => FavoriteVideoOriginSources.live(
    database: database,
    animeManager: () => animeMihonManager,
    subtitleLanguage: () => resolveSubtitleDownloadLanguage(
      explicitSubtitlePreference: jimakuDefaultLanguage,
      globalDefaultContentLanguage: defaultContentLanguage,
    ),
    cache: cache,
  );

  /// 本进程里有没有任何调用方取过 [mihonManager] / [animeMihonManager]。
  ///
  /// 这是扩展后台自动更新的「空闲」判据。两个公开 getter 只在在线源相关的地方被
  /// 取：漫画 / 视频在线源页、扩展页、在线漫画阅读与章节下载
  /// （[onlineMangaLibraryService]）、在线视频播放、全局搜索、桌面 ctl 在线路由。
  /// 运行时没有「此刻正有会话在用」的信号，装完要让运行时失效（桌面 = 重启
  /// sidecar）——于是取最保守的判据：**一旦碰过就算在用**，本进程不再自动装，
  /// 推迟到下次启动。自动更新自己建 manager 走 [_mihonManagerForAutoUpdate]，
  /// 不经公开 getter，不会把自己判成「在用」。
  bool _onlineSourcesTouched = false;

  /// 「后台自动更新扩展」开关（漫画与视频扩展共用，默认关）。
  bool get mihonExtensionAutoUpdate =>
      prefsRepo.getPref(kMihonExtensionAutoUpdatePref, defaultValue: false)
          as bool;

  Future<void> setMihonExtensionAutoUpdate(bool value) =>
      prefsRepo.setPref(kMihonExtensionAutoUpdatePref, value);

  /// 后台扩展检查要用的 manager：已建就用；没建时只有自动更新开着、平台与合规
  /// 门都过、且库里确有这个生态的已装扩展，才为它建一个（建 manager 不起
  /// sidecar，sidecar 要等真去装时才起）。其余情况返回 null，这一轮跳过——与
  /// 自动更新关着时「没用过在线源就不查」的既有行为一致。
  Future<MihonManager?> _mihonManagerForAutoUpdate(MihonMediaKind kind) async {
    final MihonManager? existing = switch (kind) {
      MihonMediaKind.manga => _mihonManager,
      MihonMediaKind.anime => _animeMihonManager,
    };
    if (existing != null) return existing;
    if (!mihonExtensionAutoUpdate || !MihonRuntimeFactory.isSupported) {
      return null;
    }
    final StoreRestrictedCapability capability = switch (kind) {
      MihonMediaKind.manga => StoreRestrictedCapability.onlineMangaSource,
      MihonMediaKind.anime => StoreRestrictedCapability.onlineVideoSource,
    };
    if (!capability.isAvailable) return null;
    final List<MangaExtensionRow> installed = await database.getMangaExtensions(
      mediaKind: kind.dbValue,
    );
    if (installed.isEmpty) return null;
    final MihonManager manager = _mihonManagerOf(kind);
    // 构造时已经起了 initialise（读库 + 拉索引）；等它完成再比版本，否则
    // installed 还是空表。
    await manager.initialise();
    return manager;
  }

  /// 一个扩展域的后台检查（漫画 / 视频同构）。
  Future<void> _runMihonExtensionProbe(
    UpdateFeedService feed,
    UpdateFeedKind kind,
    MihonMediaKind mediaKind,
  ) async {
    final MihonManager? manager = await _mihonManagerForAutoUpdate(mediaKind);
    if (manager == null) return;
    await runMihonExtensionUpdateProbe(
      feed: feed,
      kind: kind,
      refreshStores: manager.refreshStores,
      available: () => manager.available,
      installed: () => manager.installed,
      autoUpdate: mihonExtensionAutoUpdate
          ? MihonExtensionAutoUpdater(
              isIdle: () => !_onlineSourcesTouched,
              install:
                  (
                    List<MihonAvailableExtension> targets,
                    bool Function() isCancelled,
                  ) {
                    // 探针登记成库的后台工作（[_probesAsDatabaseWork]）：换库 / 关库时
                    // 和「用户开始用在线源」一样在下一条之前停下，不让关库等整批
                    // APK 下载安装跑完（BUG-5449）。
                    final DatabaseWorkToken? work = DatabaseWorkToken.current;
                    return manager.installMany(
                      targets,
                      upgrade: true,
                      // 签名变了的在 SIGNATURE_CHANGED 门就进 failed；这里再保证
                      // 后台绝不替用户信任任何新签名。
                      trustSigner: false,
                      isCancelled: () =>
                          isCancelled() || (work?.isCancelled ?? false),
                    );
                  },
            )
          : null,
    );
  }

  /// 两个生态共用的扩展宿主：桌面端一个 sidecar JVM（`-Xmx512m`，两个太贵），
  /// Android 原生宿主本来就是进程单例。生命周期归这里管——两个 manager 都以
  /// `ownsRuntime: false` 构造，退出时的 sidecar 关闭由 [_mihonRuntimeExitShutdown]
  /// 登记一次，[dispose] 也只关一次。数据目录沿用漫画那份 `mihon/`（sidecar 的
  /// 偏好 / 日志 / cookie 真值都在那下面，改路径等于让存量用户重新登录源站）。
  MihonRuntime? _mihonRuntime;
  ExitFlushCallback? _mihonRuntimeExitShutdown;
  Future<void>? _mihonRuntimeShutdown;
  MihonRuntime get _sharedMihonRuntime {
    final MihonRuntime? existing = _mihonRuntime;
    if (existing != null) return existing;
    if (!MihonRuntimeFactory.isSupported) {
      throw UnsupportedError(
        'Mihon extensions are unavailable on this platform',
      );
    }
    final MihonRuntime runtime = MihonRuntimeFactory.create(
      Directory(AppStorageArea.mihon.pathUnder(databaseDirectory.path)),
    );
    _mihonRuntime = runtime;
    if (MihonRuntimeFactory.usesDesktopSidecar) {
      _mihonRuntimeExitShutdown = ExitFlushRegistry.instance.register(
        _shutdownMihonRuntime,
      );
    }
    return runtime;
  }

  Future<void> _shutdownMihonRuntime() => _mihonRuntimeShutdown ??=
      _mihonRuntime?.dispose() ?? Future<void>.value();

  MihonManager _createMihonManager(MihonMediaKind kind) {
    final MihonRuntime runtime = _sharedMihonRuntime;
    final Directory root = Directory(
      switch (kind) {
        MihonMediaKind.manga => AppStorageArea.mihon,
        MihonMediaKind.anime => AppStorageArea.mihonAnime,
      }.pathUnder(databaseDirectory.path),
    );
    final MihonManager manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
      kind: kind,
      ownsRuntime: false,
      coverCacheMaxAge: Duration(days: prefsRepo.mangaCoverCacheMaxAgeDays),
      // 扩展仓库不内置（2026-10-09）：新装为空，由用户自己添加。
      // 只有真实 app 去拉扩展的公开下载量（一次 5 MB 量级的 GitHub API
      // 请求）；单测构造的 manager 一律不碰外网。
      fetchDownloadCounts: true,
    );
    unawaited(manager.initialise());
    return manager;
  }

  /// 小说在线源（LNReader 插件）管理器。按首次访问懒建，只有进入书的「导入」
  /// 视图在线源三段才会碰；插件运行时（headless WebView）更要等第一次真正调用
  /// 插件才起。平台门在 [isNovelOnlineSourcesAvailable]，没过门的平台别来取。
  late final OwnedSlot<LnReaderManager> _lnReaderManagerSlot =
      OwnedSlot<LnReaderManager>(
        'lnReaderManager',
        (LnReaderManager manager) => manager.dispose(),
      );
  LnReaderManager get lnReaderManager =>
      _lnReaderManagerSlot.obtain(_processLifetime, _createLnReaderManager);

  LnReaderManager _createLnReaderManager() {
    late final LnReaderManager manager;
    final Directory root = Directory(
      AppStorageArea.lnreader.pathUnder(databaseDirectory.path),
    );
    // Cloudflare 放行 cookie 落在 LNReader 根目录下（删目录即彻底卸载）。
    final LnReaderCloudflare cloudflare = LnReaderCloudflare(
      MangaCookieJar(File(path.join(root.path, 'cookies.json'))),
    );
    final WebViewLnReaderRuntime runtime = WebViewLnReaderRuntime(
      fetchBridge: LnReaderFetchBridge(
        clientFactory: createAppHttpClient,
        cloudflare: cloudflare,
      ),
      onStoragePersist: (String pluginId, Map<String, Object?> data) =>
          manager.persistStorage(pluginId, data),
    );
    manager = LnReaderManager(
      rootDirectory: root,
      runtime: runtime,
      cloudflare: cloudflare,
      httpClientFactory: createAppHttpClient,
      // 只有真实 app 进页即刷新用户添加的仓库（单测构造的 manager 不碰外网）。
      refreshOnInitialise: true,
      fetchDownloadCounts: true,
    );
    unawaited(manager.initialise());
    return manager;
  }

  /// 按 runtime 分派在线漫画书架服务。
  ///
  /// 书架条目和作品页手上只有 `bookKey` + 描述符里的 runtime，不知道该找哪个
  /// 运行时；这里是唯一的分派点。
  ///
  /// **旧 Aidoku 分支刻意不碰 [mihonManager]**：Aidoku 宿主已整体移除，这一支只
  /// 服务旧版本留下的书架条目（[LegacyAidokuLibraryAdapter] 一律回报不可用）；
  /// 在没有 Mihon 宿主的 iOS 上去取 mihonManager 会直接抛 `UnsupportedError`，
  /// 把「打开这本书」变成崩溃。
  OnlineMangaLibraryService onlineMangaLibraryService(
    OnlineMangaRuntimeKind runtime,
  ) {
    switch (runtime) {
      case OnlineMangaRuntimeKind.mihon:
        final MihonManager manager = mihonManager;
        return OnlineMangaLibraryService(
          database: manager.database,
          rootDirectory: manager.rootDirectory,
          adapter: MihonLibraryAdapter(manager),
          updateFeed: updateFeedService,
          autoDownload: _enqueueSubscribedMangaChapters,
        );
      case OnlineMangaRuntimeKind.aidoku:
        return OnlineMangaLibraryService(
          database: database,
          rootDirectory: aidokuLibraryRoot,
          adapter: const LegacyAidokuLibraryAdapter(),
          updateFeed: updateFeedService,
          autoDownload: _enqueueSubscribedMangaChapters,
        );
      // 互联对端同样不碰 [mihonManager]：它五端都可用，而 mihonManager 在
      // 没有 Mihon 宿主的平台（iOS）上直接抛 UnsupportedError。
      case OnlineMangaRuntimeKind.interconnect:
        return OnlineMangaLibraryService(
          database: database,
          rootDirectory: interconnectMangaLibraryRoot,
          adapter: const InterconnectLibraryAdapter(),
          autoDownload: _enqueueSubscribedMangaChapters,
        );
      // 网页漫画同样不碰 [mihonManager]（不依赖任何扩展运行时）；iOS 上由
      // 适配器的合规门回报不可用。
      case OnlineMangaRuntimeKind.web:
        return OnlineMangaLibraryService(
          database: database,
          rootDirectory: webComicLibraryRoot,
          adapter: WebComicLibraryAdapter(
            adFilterEnabled: () => prefsRepo.webComicAdFilter,
          ),
          autoDownload: _enqueueSubscribedMangaChapters,
        );
      // Kavita 同样五端可用，不碰 [mihonManager]；服务器配置每次现读偏好。
      case OnlineMangaRuntimeKind.kavita:
        return OnlineMangaLibraryService(
          database: database,
          rootDirectory: kavitaMangaLibraryRoot,
          adapter: KavitaLibraryAdapter(servers: () => prefsRepo.kavitaServers),
          updateFeed: updateFeedService,
          autoDownload: _enqueueSubscribedMangaChapters,
        );
    }
  }

  /// 订阅自动下载的生产入队口（[OnlineMangaLibraryService.autoDownload]）：
  /// 五个运行时的书架服务共用，不管新章是后台探针还是作品页刷出来的都走这里。
  /// `auto_ocr` 取作品页 chip 的持久值。
  Future<void> _enqueueSubscribedMangaChapters(
    OnlineMangaLibraryEntry entry,
    List<OnlineMangaChapter> chapters,
  ) => mangaDownloadService.enqueueChapters(
    entry: entry,
    chapters: chapters,
    autoOcr: mangaDownloadAutoOcr,
  );

  /// 网页漫画书架条目的旧落盘根（只为 [OnlineMangaLibraryService] 的构造参数；
  /// 新条目一律住 `fushi_books`，这里从不写东西）。目录名是持久化名，冻结。
  Directory get webComicLibraryRoot =>
      Directory(AppStorageArea.webComic.pathUnder(databaseDirectory.path));

  /// Kavita 漫画书架条目的旧式落盘根（新条目住 `<fushi_books>/<bookKey>`，见
  /// [OnlineMangaLibraryService.rootDirectory]）。
  Directory get kavitaMangaLibraryRoot =>
      Directory(AppStorageArea.kavitaManga.pathUnder(databaseDirectory.path));

  /// 互联漫画源书架条目的本地落盘根（占位 manga.json、封面、章节页缓存）。
  ///
  /// 与 Aidoku 的根平级、各自独立：删一个源的缓存不该波及另一个。
  Directory get interconnectMangaLibraryRoot => Directory(
    AppStorageArea.interconnectManga.pathUnder(databaseDirectory.path),
  );

  /// 旧 Aidoku 书架条目的本地落盘根（占位 manga.json、封面、已下载章节）。
  ///
  /// Aidoku 宿主已移除，但目录名 `aidoku` 是磁盘持久化名（冻结）：旧条目的封面与
  /// 已下载章节仍在这里，删除条目时也要按它清理。
  Directory get aidokuLibraryRoot =>
      Directory(AppStorageArea.aidoku.pathUnder(databaseDirectory.path));

  late final OwnedSlot<AnimeDownloadSubscriptionService>
  _animeDownloadSubscriptionServiceSlot =
      OwnedSlot<AnimeDownloadSubscriptionService>(
        'animeDownloadSubscriptionService',
        (AnimeDownloadSubscriptionService service) => service.stop(),
      );
  AnimeDownloadSubscriptionService? get _animeDownloadSubscriptionService =>
      _animeDownloadSubscriptionServiceSlot.valueOrNull;
  AnimeDownloadSubscriptionService? get animeDownloadSubscriptionService =>
      _animeDownloadSubscriptionService;

  /// schema v78 的通用视频下载闭环的整套运行时（流水线 / 订阅 / 保活 / 刮削协调 / 补字幕 /
  /// 来源注册表 / 后端 / 缺字幕重试，见 [VideoDownloadPipelineRuntime]）。旧 JSON service
  /// 仅继续兼容本次启动后由旧对话框新写入的计划；启动前已有 JSON 会先迁入这里并归档。
  ///
  /// 槽位里存的就是握着这一代连接的那些对象本身：它们只在 [OwnedSlot.obtain] 的工厂里
  /// 构造（[_buildVideoDownloadPipelineRuntime]，工厂之前的异步准备只建不握连接的来源
  /// client），构造即登记在这一代上、随这一代收尾，下一代拿到的一定是按新连接重建的一套。
  /// 排空上限只由退出路径给（[DatabaseSession.drainTimeout]，见
  /// [VideoDownloadPipelineService.stop]）：迁移导入 / 备份导入 / 数据根迁移要等到真收尾。
  late final OwnedSlot<VideoDownloadPipelineRuntime>
  _videoDownloadPipelineRuntimeSlot = OwnedSlot<VideoDownloadPipelineRuntime>(
    'videoDownloadPipelineRuntime',
    (VideoDownloadPipelineRuntime runtime) => runtime.dispose(),
  );
  VideoDownloadPipelineRuntime? get _videoDownloadPipelineRuntime =>
      _videoDownloadPipelineRuntimeSlot.valueOrNull;

  /// 「这一代要下载流水线运行时」（BUG-1738 的语义位）+ 这一代运行时的启动 / 重建队列。
  ///
  /// [reloadVideoDownloadPipelineRuntime] 曾拿 `_videoDownloadPipelineService
  /// == null` 当门闩，把「还没到启动时机」和「重启中途失败死掉」混成一态：一旦启动抛出，
  /// service 永久留 null，此后所有设置变更都在门闩上原地返回，管线再也救不回来。意图与
  /// 结果分开存：[startAnimeDownloadService] 走到该起运行时那一步时把这一项登记在它那一代
  /// 上（意图），运行时本身在 [_videoDownloadPipelineRuntimeSlot]（结果，可能因启动失败
  /// 而空着，下一次设置变更再建）。这一代关闭时两者都清空；这一项的收尾等在飞的启动 /
  /// 重建落地（它们停在各自的 await 上，见 [DatabaseSession.whileOpen]）。
  late final OwnedSlot<_VideoDownloadPipelineLaunch>
  _videoDownloadPipelineLaunchSlot = OwnedSlot<_VideoDownloadPipelineLaunch>(
    'videoDownloadPipelineLaunch',
    (_VideoDownloadPipelineLaunch launch) => launch.lane.settled(),
  );
  VideoDownloadPipelineService? get _videoDownloadPipelineService =>
      _videoDownloadPipelineRuntime?.pipeline;
  VideoDownloadPipelineService? get videoDownloadPipelineService =>
      _videoDownloadPipelineService;
  VideoDownloadSubscriptionService? get _videoDownloadSubscriptionService =>
      _videoDownloadPipelineRuntime?.subscriptions;
  VideoDownloadSubscriptionService? get videoDownloadSubscriptionService =>
      _videoDownloadSubscriptionService;
  VideoResourceRegistry? get _videoResourceRegistry =>
      _videoDownloadPipelineRuntime?.providers.resources;
  VideoResourceRegistry? get videoResourceRegistry => _videoResourceRegistry;
  VideoSubtitleRegistry? get _videoSubtitleRegistry =>
      _videoDownloadPipelineRuntime?.providers.subtitles;
  VideoSubtitleRegistry? get videoSubtitleRegistry => _videoSubtitleRegistry;

  // 交互式查字幕（字幕工作台 / 浏览器扩展桥）按需建的字幕来源 registry（下载管线
  // 没起时才有值）。
  VideoSubtitleRegistry? _onDemandSubtitleRegistry;

  /// 交互式查字幕用的字幕来源 registry：视频的字幕工作台（单集 / 合集）与浏览器
  /// 扩展的查字幕桥共用这一个入口。
  ///
  /// 优先复用下载管线那一套（同一批 provider 实例、同一份 AJATT 目录缓存）。但
  /// 管线只在**浏览（下载）模块开着**、且 [startAnimeDownloadService] 跑完前面的
  /// 旧任务迁移 / torrent 会话恢复之后才启动，而「给一个视频找字幕」跟下不下载种子
  /// 毫无关系。BUG-3000：字幕工作台曾直接读 [videoSubtitleRegistry]，管线没起来
  /// （模块关着 / 启动途中 / 启动抛错）时拿到 null，合集页就报「请先填写 Jimaku
  /// API key」、单集页静默显示「找不到字幕」——哪怕输入框里的 key 好好的。所以管线
  /// 不在时按同一份工厂现建一套，缓存复用；配置变更由
  /// [reloadVideoDownloadPipelineRuntime] 统一作废。
  ///
  /// 返回 null = 一个来源都没配（全部关闭 / 缺 key）。
  Future<VideoSubtitleRegistry?> subtitleSearchRegistry() async {
    final VideoSubtitleRegistry? pipeline = _videoSubtitleRegistry;
    if (pipeline != null) {
      // 管线起来了就不再留第二套（多一套 = 多一份 http client + 多一份 9 MB 目录）。
      _disposeOnDemandSubtitleRegistry();
      return pipeline.providers.isEmpty ? null : pipeline;
    }
    final VideoSubtitleRegistry? cached = _onDemandSubtitleRegistry;
    if (cached != null) return cached;
    final List<VideoSubtitleProvider> providers =
        await createConfiguredVideoSubtitleProviders(
          prefs: prefsRepo,
          httpClientFactory: createDownloadHttpClient,
          supportRootProvider: AppPaths.supportRootDirectory,
        );
    if (providers.isEmpty) return null;
    return _onDemandSubtitleRegistry = VideoSubtitleRegistry(providers);
  }

  void _disposeOnDemandSubtitleRegistry() {
    _onDemandSubtitleRegistry?.close();
    _onDemandSubtitleRegistry = null;
  }

  /// 刮削后自动补字幕（BUG-1698）。与 [_videoSubtitleRegistry] 同生命周期：
  /// 用户改了字幕来源/语言后 `reloadVideoDownloadPipelineRuntime` 会一起重建。
  VideoSubtitleBackfillService? get _videoSubtitleBackfillService =>
      _videoDownloadPipelineRuntime?.subtitleBackfill;

  /// 控制通道（`fushi_cli video sub-fetch / sub-search / sub-get`）用的同一个服务；
  /// 下载管线运行时没起来时为 null。
  VideoSubtitleBackfillService? get videoSubtitleBackfillService =>
      _videoSubtitleBackfillService;

  /// 每系列字幕语言记忆（[_seriesSubtitleLanguage] 的公开入口）。
  String? seriesSubtitleLanguage(String seriesKey) =>
      _seriesSubtitleLanguage(seriesKey);

  /// 下载后缺字幕的定期重试（[retryUnavailableDownloadSubtitles]）在跑一轮。定时器本身
  /// 属于运行时（[VideoDownloadPipelineRuntime]），与下载管线同起停；每行自带退避间隔，
  /// 周期只决定多久看一眼有没有到期的行。
  bool _downloadSubtitleRetryRunning = false;

  /// 跑一轮下载后缺字幕重试，[database] 与 [service] 是定时器所属那套运行时的。闸门与
  /// 刮削后补字幕相同：偏好关了 / 没配任何在线字幕来源时整轮静默跳过；上一轮还没跑完就
  /// 不叠加。
  Future<void> _retryDownloadSubtitles(
    FushiDatabase database,
    VideoSubtitleBackfillService service,
  ) async {
    if (_downloadSubtitleRetryRunning || !videoSubtitleBackfillAfterScrape) {
      return;
    }
    if (service.registry.providers.isEmpty) return;
    _downloadSubtitleRetryRunning = true;
    try {
      final DownloadSubtitleRetryReport report =
          await runDownloadSubtitleRetryRound(
            database: database,
            service: service,
            seriesLanguage: _seriesSubtitleLanguage,
            now: DateTime.now(),
          );
      if (report.attempted > 0) {
        debugPrint(
          '[subtitle-retry] attempted ${report.attempted}, '
          'installed ${report.installed}, settled ${report.settled}',
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel._retryDownloadSubtitles',
        e,
        stack,
      );
    } finally {
      _downloadSubtitleRetryRunning = false;
    }
  }

  /// 内置 libtorrent 下载宿主。**懒建**：只在第一次真的要用下载后端时才创建
  /// （见 [_ensureEmbeddedTorrentHost]）；DLL 缺失/加载失败为 null，服务回退外接
  /// qb。app 释放时 dispose。
  ///
  /// BUG-1053：以前是在 [startAnimeDownloadService] 里对**所有桌面用户无条件**
  /// 创建——而创建 = 起一个 libtorrent session（绑 6881 TCP+UDP + 默认开 DHT）。
  /// 于是没有任何下载任务的用户，只要 Fushi 开着就一直在跑全球 DHT，路由器
  /// NAT/conntrack 被小包撑爆 → 整机网络周期性高延迟，关掉 Fushi 即恢复。
  ///
  /// BUG-3577：这里只持有工作 isolate 的客户端，宿主与 session 本体在工作
  /// isolate 里——UI isolate 不碰 libtorrent 的任何同步 FFI。
  ///
  /// 槽位管懒建去重（同一时刻只起一个工作 isolate）、释放与懒建竞发，以及
  /// 工作 isolate 意外退出后摘下失效客户端（下次需要时重建，见
  /// [_onEmbeddedTorrentHostLost]）。
  final EmbeddedTorrentHostSlot _embeddedTorrentHostSlot =
      EmbeddedTorrentHostSlot();
  EmbeddedTorrentHostClient? get _embeddedTorrentHost =>
      _embeddedTorrentHostSlot.current;
  EmbeddedTorrentHostClient? get embeddedTorrentHost => _embeddedTorrentHost;

  /// 内置引擎当前会话的 resume 落盘口；没有会话时为 null（不为存 resume 去建会话）。
  /// 投递后的 checkpoint 与周期保存只经它落盘；测试换成可观察的替身。
  @visibleForTesting
  EmbeddedResumeSnapshotSaver? get embeddedResumeSnapshotSaver =>
      _embeddedTorrentHost?.saveResumeSnapshot;

  /// 进程退出前把 resume 写穿（登记在 [ExitFlushRegistry]，见
  /// [_flushEmbeddedTorrentForExit]）。
  ExitFlushCallback? _embeddedTorrentExitFlush;

  /// BUG-2950：内置引擎会话级网络诊断（fake-ip 掐断 UDP / DHT 不可达）。
  /// 下载页横幅与种子详情的网络行照此展示；host 未建时恒为 none。
  final ValueNotifier<TorrentNetworkIssue> torrentNetworkIssue =
      ValueNotifier<TorrentNetworkIssue>(TorrentNetworkIssue.none);

  TrackerSubscriptionService? _trackerSubscriptionService;
  TrackerSubscriptionService get _trackers => _trackerSubscriptionService ??=
      TrackerSubscriptionService(httpClientFactory: createDownloadHttpClient);

  Future<List<String>> refreshTrackerSubscription({
    String? sourceUrl,
    bool forceRefresh = true,
  }) {
    final QbConnectionConfig config = effectiveTorrentConfig(
      prefsRepo.qbConnectionConfig,
    );
    return _trackers.fetch(
      sourceUrl ?? config.trackerSubscriptionUrl,
      forceRefresh: forceRefresh,
    );
  }

  /// 内置下载根集合（懒建 host 时需要）。[startAnimeDownloadService] 里算好存下，
  /// 避免懒建路径再去 await 一次目录解析。TODO-1961：活动根 = 用户配置目录（未配置
  /// 或不可用时 = 默认根），历史根让改过目录的旧任务在下载页仍然可见。
  TorrentSaveRoots? _embeddedTorrentSaveRoots;

  /// 默认下载根 `<documents>/anime_downloads/content`（设置页展示与「恢复默认」用）。
  String? _downloadDefaultSaveRoot;

  /// TODO-1961-a：resume data 目录 `<documents>/anime_downloads/resume`。
  /// 与 `plans/` / `subs/` 同级 —— 它是 app 状态（哪些种子该活着），跟数据根走，
  /// **不**跟用户配置的下载根走。
  String? _embeddedTorrentResumeDir;

  /// 数据根迁移前已经释放内置引擎（见 [releaseEmbeddedTorrentForDataRootMove]）。
  bool _embeddedTorrentReleasedForDataRootMove = false;

  /// BUG-3541：数据根迁移搬文件**之前**停下内置 torrent 引擎。
  ///
  /// 引擎握着下载内容的文件句柄（Windows 上目录 rename 会因此失败），也会把
  /// resume 按**旧绝对路径**落到旧 resume 目录。这里先强制落一次 resume（让迁移器
  /// 改写的是最新状态），再关 session，并禁止本进程再懒建——迁移成功后进程重启，
  /// 新进程按改写过的 resume 恢复。
  ///
  /// 返回时 session 已关、文件句柄已放（在途的懒建也等它落地后一并关掉）。
  Future<void> releaseEmbeddedTorrentForDataRootMove() async {
    _embeddedTorrentReleasedForDataRootMove = true;
    _animeDownloadService?.stop();
    _stopTorrentNetworkMonitor();
    final Future<EmbeddedTorrentHostClient?> releasing =
        _embeddedTorrentHostSlot.take();
    _unregisterEmbeddedTorrentExitFlush();
    final EmbeddedTorrentHostClient? host = await releasing;
    await host?.dispose(keepIds: _animeDownloadPlanIds);
  }

  /// 当前仍存在的计划 id 集合（= infohash）。resume 剪枝的真相源：不在这个集合
  /// 里的 `.resume` 文件一律删，否则用户删掉的任务会在下次启动复活成一个 UI 里
  /// 看不见、却在后台做种的种子。每轮 tick 与启动时刷新。
  ///
  /// **null = 尚未从计划仓库加载过**，绝不能退化成空集合：空集合是「用户真的
  /// 一个计划都没有」的合法取值，会让剪枝删光所有 `.resume`。两者混为一谈时，
  /// 启动竞态里一次早到的剪枝就会把用户全部下载/做种任务永久蒸发
  /// （见 [pruneResumeFiles] 的哨兵与 [startAnimeDownloadService] 的顺序注释）。
  Set<String>? _animeDownloadPlanIds;

  /// [_animeDownloadPlanIds] 的只读快照（null = 还没加载过）。
  @visibleForTesting
  Set<String>? get animeDownloadKeepIdsForTesting {
    final Set<String>? ids = _animeDownloadPlanIds;
    return ids == null ? null : Set<String>.unmodifiable(ids);
  }

  /// 已配对设备借本机引擎下载时登记的种子（`/api/torrent-engine`）。下载中心起来、
  /// 数据根定下来后才建；并进 [_animeDownloadPlanIds]，否则 resume 剪枝会删掉
  /// 远程任务、重启后也不续传。
  PeerTorrentLeaseStore? _peerTorrentLeases;

  /// 启动时用户配置的下载目录不可用（不存在且建不出/写不进）时记下原因与路径，
  /// 设置页据此显示警告。**不静默**：回退默认根这件事必须让用户看见。
  DownloadSaveRootIssue? _downloadSaveRootIssue;
  String? _downloadSaveRootRejectedPath;

  /// 内置宿主**能**建出来时同步给出 DLL 能力（不建 session、不起 isolate）；
  /// 不支持的平台 / 无保存路径 / 已为数据根迁移释放 / DLL 不可用 → null，调用方
  /// 回退外接 qb。同步的后端工厂靠它决定交不交内置代理。
  EmbeddedTorrentHostCapabilities? _embeddedTorrentHostCapabilities() {
    // 数据根迁移已把引擎停下、resume 交给迁移器改写（BUG-3541）：本进程随后
    // 重启，不得再懒建一个按旧路径落盘的 session。
    if (!isEmbeddedTorrentHostPrepared || !_supportsEmbeddedTorrent()) {
      return null;
    }
    return EmbeddedTorrentHost.probeCapabilities();
  }

  /// 需要真会话时才建（幂等、并发去重）。不支持的平台 / 无保存路径 / DLL 不可用
  /// → null，调用方自然回退外接 qb。
  ///
  /// 完成时用户配置已经**按序投递**进工作 isolate：等这个 future 的代理随后
  /// 发出的 add 一定排在限速/会话设置/上传策略之后执行。
  Future<EmbeddedTorrentHostClient?> _ensureEmbeddedTorrentHost() {
    return _embeddedTorrentHostSlot.ensure(
      () {
        if (_embeddedTorrentHostCapabilities() == null) return null;
        final TorrentSaveRoots roots = _embeddedTorrentSaveRoots!;
        final String resumeDir = _embeddedTorrentResumeDir!;
        return _openEmbeddedTorrentHost(
          EmbeddedTorrentHostOpenArgs(
            baseSavePath: roots.active,
            legacySavePaths: roots.legacy.toList(growable: false),
            resumeDir: resumeDir,
            restoreIds: _animeDownloadPlanIds,
            // 恢复阶段先保持 DHT 静默；host 读完 torrent 状态后再按实际下载/
            // 允许做种工作恢复用户配置，避免仅有历史 resume 时启动即广播。
            enableDht: false,
          ),
        );
      },
      onOpened: _onEmbeddedTorrentHostOpened,
      onLost: _onEmbeddedTorrentHostLost,
    );
  }

  /// 起工作 isolate 并在其中打开宿主（AppModel 里唯一建 session 的调用点）。
  Future<EmbeddedTorrentHostClient?> _openEmbeddedTorrentHost(
    EmbeddedTorrentHostOpenArgs args,
  ) {
    return EmbeddedTorrentHostClient.open(args);
  }

  /// 客户端挂进槽位（仍归本 AppModel 所有）后同步调用。
  void _onEmbeddedTorrentHostOpened(EmbeddedTorrentHostClient host) {
    // 建好即把已保存的资源限制/会话设置铺上（不必等用户改设置）。
    _applyEmbeddedTorrentLimits(prefsRepo.qbConnectionConfig);
    _startTorrentNetworkMonitor();
    _embeddedTorrentExitFlush ??= ExitFlushRegistry.instance.register(
      _flushEmbeddedTorrentForExit,
    );
  }

  /// 工作 isolate 意外退出（崩溃 / 未捕获错误；它在退出前已关掉 session）：
  /// 槽位已摘下失效客户端，这里停掉只服务它的网络监视。下一次要用内置引擎时
  /// [_ensureEmbeddedTorrentHost] 按当前计划集合重建并恢复 resume；退出 flush
  /// 读的是槽位当前值，留着登记即可。
  void _onEmbeddedTorrentHostLost(EmbeddedTorrentHostClient host) {
    _stopTorrentNetworkMonitor();
    debugPrint(
      '[torrent] embedded torrent worker exited unexpectedly; '
      'the session will be rebuilt on next use',
    );
  }

  /// 退出 flush：把最新 resume 写穿（不关 session，进程随后 `exit(0)`）。
  /// 桌面退出走 flush 后快杀、不经 [dispose]，没有这一步，「退出前最后一次保存」
  /// 根本不会发生，只剩最多一分钟前的周期保存。
  Future<void> _flushEmbeddedTorrentForExit() async {
    await _embeddedTorrentHost?.flushResumeForExit(_animeDownloadPlanIds);
  }

  void _unregisterEmbeddedTorrentExitFlush() {
    final ExitFlushCallback? flush = _embeddedTorrentExitFlush;
    _embeddedTorrentExitFlush = null;
    if (flush != null) ExitFlushRegistry.instance.unregister(flush);
  }

  // ── BUG-2950：fake-ip 绕行 + 会话级网络诊断 ──────────────────────────────
  //
  // DHT 每次从停到跑（host 按有无下载/做种任务启停 DHT）时：重新判一次系统 DNS
  // 是否 fake-ip；是就经 DoH 拿 DHT 引导点与公共 UDP tracker 的真实 IP，节点灌进
  // 路由表、tracker 追加到所有任务。诊断按 DHT 实际运行状态算，DHT 闲置时不报。

  Timer? _torrentNetworkTimer;
  bool _torrentFakeIpDetected = false;
  FakeIpTorrentBypass _torrentFakeIpBypass = FakeIpTorrentBypass.empty;
  DateTime? _torrentDhtRunningSince;
  bool _torrentBypassFed = false;
  bool _torrentFakeIpProbing = false;

  static const Duration _kTorrentNetworkTick = Duration(seconds: 20);

  void _startTorrentNetworkMonitor() {
    _torrentNetworkTimer?.cancel();
    _torrentNetworkTimer = Timer.periodic(
      _kTorrentNetworkTick,
      (_) => unawaited(_torrentNetworkTick()),
    );
    unawaited(_torrentNetworkTick());
  }

  void _stopTorrentNetworkMonitor() {
    _torrentNetworkTimer?.cancel();
    _torrentNetworkTimer = null;
    _torrentDhtRunningSince = null;
    _torrentBypassFed = false;
    torrentNetworkIssue.value = TorrentNetworkIssue.none;
  }

  Future<void> _torrentNetworkTick() async {
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (host == null) {
      torrentNetworkIssue.value = TorrentNetworkIssue.none;
      return;
    }
    final FtSessionStatus? status;
    try {
      status = await host.sessionStatus();
    } on EmbeddedTorrentWorkerClosed {
      return; // 宿主在这次查询途中被释放。
    } on EmbeddedTorrentWorkerError catch (e, stack) {
      // 定时器里 unawaited 跑的：不接住就是 zone 未处理异步错误。
      ErrorLogService.instance.log('AppModel.torrentNetworkTick', e, stack);
      return;
    }
    // 等回执期间 AppModel 可能已 dispose / host 被换掉：通知器不再归本轮所有。
    if (status == null || !identical(host, _embeddedTorrentHost)) return;
    if (!status.dhtRunning) {
      _torrentDhtRunningSince = null;
      _torrentBypassFed = false;
    } else if (_torrentDhtRunningSince == null) {
      _torrentDhtRunningSince = DateTime.now();
      await _refreshTorrentFakeIpBypass(host);
      // DoH 探测期间 AppModel 可能已 dispose（host 置 null、notifier 已释放）
      // 或 host 被换掉：此时 host 与通知器都不再归本轮所有，不得再写。
      if (!identical(host, _embeddedTorrentHost)) return;
    }
    if (status.dhtRunning &&
        !_torrentBypassFed &&
        _torrentFakeIpBypass.dhtNodes.isNotEmpty) {
      host.post('addDhtNodes', host.addDhtNodes(_torrentFakeIpBypass.dhtNodes));
      _torrentBypassFed = true;
    }
    final DateTime? since = _torrentDhtRunningSince;
    torrentNetworkIssue.value = diagnoseTorrentNetwork(
      dhtEnabled: status.dhtRunning,
      dhtNodes: status.dhtNodes,
      sessionAge: since == null
          ? Duration.zero
          : DateTime.now().difference(since),
      fakeIpDetected: _torrentFakeIpDetected,
    );
  }

  Future<void> _refreshTorrentFakeIpBypass(
    EmbeddedTorrentHostClient host,
  ) async {
    if (_torrentFakeIpProbing) return;
    _torrentFakeIpProbing = true;
    try {
      _torrentFakeIpDetected = await isFakeIpDnsActive();
      if (!_torrentFakeIpDetected) {
        _torrentFakeIpBypass = FakeIpTorrentBypass.empty;
        return;
      }
      final http.Client client = createAppHttpIoClient();
      try {
        _torrentFakeIpBypass = await resolveFakeIpTorrentBypass(
          doh: DohResolver(client: client),
          udpTrackers: kPublicTrackers,
        );
      } finally {
        client.close();
      }
      _torrentBypassFed = false;
      if (identical(host, _embeddedTorrentHost)) {
        host.post(
          'setExtraTrackers',
          host.setExtraTrackers(_torrentFakeIpBypass.trackers),
        );
      }
      debugPrint(
        '[torrent] fake-ip DNS detected; real-IP bypass: '
        '${_torrentFakeIpBypass.dhtNodes.length} DHT nodes, '
        '${_torrentFakeIpBypass.trackers.length} UDP trackers',
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.torrentFakeIpBypass', e, stack);
    } finally {
      _torrentFakeIpProbing = false;
    }
  }

  /// 默认下载根（未解析完成前为空串）。
  String get downloadDefaultSaveRoot => _downloadDefaultSaveRoot ?? '';

  /// 解析并记下默认下载根 `<documents>/anime_downloads/content`。幂等。
  ///
  /// 与下载中心（[startAnimeDownloadService]）解耦：那条服务只在「浏览」模块启用时
  /// 才起（iOS 上恒不可用），而 iOS 照样能从用户自配服务器「下载到本机」，
  /// 落点不能依赖它有没有跑过（[discoveryDownloadDirFor]）。
  Future<String> _resolveDownloadDefaultSaveRoot() async {
    final String? known = _downloadDefaultSaveRoot;
    if (known != null) return known;
    return _downloadDefaultSaveRoot = await DownloadRoot.defaultRoot();
  }

  /// 本会话已经探测过可用性的配置下载根（[_effectiveDownloadSaveRoot] 只探一次）。
  String? _downloadSaveRootProbed;

  /// 当前生效的下载根：用户配置的目录（可用时）→ 默认根。
  ///
  /// 配置目录不可用（拔掉的 SD 卡 / 外置盘）时回退默认根并记下原因，设置页显示
  /// 警告——与下载中心启动时的判据同一个（[checkDownloadSaveRoot]），但不依赖下载
  /// 中心起没起：在线漫画、音乐插件、发现页下载在 iOS / 「浏览」关闭时也要落盘。
  Future<String> _effectiveDownloadSaveRoot() async {
    final String? active = _embeddedTorrentSaveRoots?.active;
    if (active != null && active.isNotEmpty) return active;
    final String configured = _configuredDownloadSaveRoot;
    if (configured.isEmpty) return _resolveDownloadDefaultSaveRoot();
    if (_downloadSaveRootProbed != configured) {
      final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(
        configured,
      );
      _downloadSaveRootProbed = configured;
      if (issue != null) {
        _downloadSaveRootIssue = issue;
        _downloadSaveRootRejectedPath = configured;
        notifyListeners();
      }
    }
    if (_downloadSaveRootRejectedPath == configured) {
      return _resolveDownloadDefaultSaveRoot();
    }
    return configured;
  }

  /// 当前下载布局：生效根 + 历史根（默认根与改目录前用过的根）。
  ///
  /// 所有下载域的落点都从这里派生（[DownloadRoot.install] 装的就是它）。
  Future<DownloadLayout> currentDownloadLayout() async {
    final String root = await _effectiveDownloadSaveRoot();
    final String defaultRoot = await _resolveDownloadDefaultSaveRoot();
    final List<String> history = _prefsRepo == null
        ? const <String>[]
        : decodeSaveRootHistory(prefsRepo.downloadSaveRootHistory);
    return DownloadLayout(
      root: root,
      legacyRoots: <String>[defaultRoot, ...history],
    );
  }

  /// 已保存的下载根配置（空串 = 用默认根）。
  ///
  /// 走 `_prefsRepo?`（而非 `prefsRepo` 的 `!`）：设置区块能在 AppModel 尚未
  /// `initialise()` 的场景下被构建（widget 测试直接 new AppModel 建区块，
  /// 见 test/pages/torrent_settings_field_width_test.dart），此时 `_prefsRepo`
  /// 还是 null，用 `!` 会在 build 里抛 TypeError 把整块设置炸掉。
  String get _configuredDownloadSaveRoot =>
      _prefsRepo?.downloadSaveRoot.trim() ?? '';

  /// 当前生效的下载根（新任务落点）。未解析完成时回退到已保存的配置值/空串。
  String get downloadSaveRoot =>
      _embeddedTorrentSaveRoots?.active ??
      (_configuredDownloadSaveRoot.isNotEmpty
          ? _configuredDownloadSaveRoot
          : downloadDefaultSaveRoot);

  /// 当前是否在用默认下载根（设置页据此禁用「恢复默认」）。
  bool get downloadSaveRootIsDefault => _configuredDownloadSaveRoot.isEmpty;

  /// 启动时配置目录不可用而回退默认根的原因（null = 没发生过回退）。
  DownloadSaveRootIssue? get downloadSaveRootIssue => _downloadSaveRootIssue;

  /// 被拒绝的配置目录（配合 [downloadSaveRootIssue] 提示用户具体是哪个目录）。
  String? get downloadSaveRootRejectedPath => _downloadSaveRootRejectedPath;

  /// TODO-1961：改下载目录。校验通过才落盘，**只影响之后新增的任务**——旧根进历史
  /// 根列表（下载页仍认得旧任务），已在跑的种子不动（不 move_storage）。
  /// 返回 null = 成功；非 null = 目录不可用的原因，调用方必须反馈给用户。
  Future<DownloadSaveRootIssue?> setDownloadSaveRoot(String newRoot) async {
    final String trimmed = newRoot.trim();
    if (trimmed.isEmpty) return DownloadSaveRootIssue.notAbsolute;
    final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(trimmed);
    if (issue != null) return issue;
    await _applyDownloadSaveRoot(trimmed);
    return null;
  }

  /// 恢复默认下载根（清空配置 key）。旧根同样降级为历史根，不丢任务。
  Future<void> resetDownloadSaveRoot() => _applyDownloadSaveRoot('');

  /// 旧下载根里有没有可以搬的已下载内容（在线漫画 / 音乐插件曲目）。设置页据此
  /// 决定改目录时要不要问「把已下载的内容一起搬过去吗」。
  Future<bool> downloadRootHasMovableContent() async => _downloadRootMigrator()
      .hasMovableContent(await _effectiveDownloadSaveRoot());

  DownloadRootMigrator _downloadRootMigrator() =>
      DownloadRootMigrator(database: database);

  /// 设置页的改下载根入口：[newRoot] 空串 = 恢复默认根。
  ///
  /// [moveContent]=true 时先把旧根里可搬的域（[kMigratableDownloadDomains]）搬到新根
  /// 并改写书库路径，**搬成功才切根**；搬失败旧根原样生效、返回原因（不静默）。
  /// torrent 与发现页下载从不搬（见 [kMigratableDownloadDomains]）。[busyReason] 由
  /// 调用方给出（还有在写这些目录的下载任务时非空），非空则拒绝搬移。
  Future<({DownloadSaveRootIssue? issue, DownloadRootMoveReport? move})>
  changeDownloadSaveRoot(
    String newRoot, {
    required bool moveContent,
    String? busyReason,
  }) async {
    final String trimmed = newRoot.trim();
    if (trimmed.isNotEmpty) {
      final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(trimmed);
      if (issue != null) return (issue: issue, move: null);
    }
    DownloadRootMoveReport? report;
    if (moveContent) {
      final String oldRoot = await _effectiveDownloadSaveRoot();
      final String newActive = trimmed.isEmpty
          ? await _resolveDownloadDefaultSaveRoot()
          : trimmed;
      report = await _downloadRootMigrator().move(
        oldRoot: oldRoot,
        newRoot: newActive,
        busyReason: busyReason,
      );
      if (!report.succeeded) return (issue: null, move: report);
    }
    await _applyDownloadSaveRoot(trimmed);
    OnlineMangaReshelf.notifyChanged();
    return (issue: null, move: report);
  }

  /// 落盘 + 就地换活动根。[newRoot] 空串 = 恢复默认根。
  Future<void> _applyDownloadSaveRoot(String newRoot) async {
    final String previousActive =
        _embeddedTorrentSaveRoots?.active ?? prefsRepo.downloadSaveRoot.trim();
    await prefsRepo.setDownloadSaveRoot(newRoot);
    if (previousActive.isNotEmpty) {
      await prefsRepo.setDownloadSaveRootHistory(
        encodeSaveRootHistory(<String>[
          previousActive,
          ...decodeSaveRootHistory(prefsRepo.downloadSaveRootHistory),
        ]),
      );
    }
    final String active = newRoot.trim().isEmpty
        ? downloadDefaultSaveRoot
        : newRoot.trim();
    final TorrentSaveRoots? existing = _embeddedTorrentSaveRoots;
    if (existing != null) {
      _embeddedTorrentSaveRoots = existing.withActive(active);
    } else if (active.isNotEmpty) {
      _embeddedTorrentSaveRoots = TorrentSaveRoots(
        active: active,
        legacy: <String>[
          if (previousActive.isNotEmpty) previousActive,
          ...decodeSaveRootHistory(prefsRepo.downloadSaveRootHistory),
        ],
      );
    }
    // 会话已在跑：就地换根，绝不重建 session（重建 = 掐断当前下载与做种）。
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (active.isNotEmpty && host != null) {
      host.post('setActiveSaveRoot', host.setActiveSaveRoot(active));
    }
    // 用户显式改过目录，之前的启动回退警告作废。
    _downloadSaveRootProbed = null;
    _downloadSaveRootIssue = null;
    _downloadSaveRootRejectedPath = null;
    notifyListeners();
  }

  /// 在飞的 [startAnimeDownloadService]（并发去重用；落地后清空）。
  Future<void>? _animeDownloadServiceStarting;

  /// 下载中心（番剧下载完成监听 + 内置引擎落盘路径）的**唯一**启动入口：启动时
  /// 与「功能模块」开关打开「浏览」时都走这里，模块门也只在这里判。
  ///
  /// 反馈 cliIUL82nf：以前只有 init 在「浏览」开着时起一次服务，会话中途从
  /// [setModuleEnabled] 打开模块不补跑，[_embeddedTorrentSaveRoots] 一直是 null，
  /// 内置引擎被判未就绪，下载后端引导还把它说成「缺少运行库」。
  ///
  /// 并发调用共享同一个在飞 future（init 与模块开关可能撞在一起），完成后清空，
  /// 下次调用由 [startAnimeDownloadService] 自身的幂等判断兜住。失败只记日志、
  /// 不抛：调用方都是 fire-and-forget，或（下载后端引导）随后按就绪判据重读状态。
  Future<void> ensureAnimeDownloadServiceRunning() {
    // 在飞的启动只对它所属的那一代算数：上一代一开始关闭，它的启动就停在当时那个 await 上
    // （[DatabaseSession.whileOpen]），不能让新一代的调用搭它的车。
    final DatabaseSession? session = _session;
    final Future<void>? inFlight = _animeDownloadServiceStarting;
    if (inFlight != null &&
        identical(_animeDownloadServiceStartingSession, session)) {
      return inFlight;
    }
    if (!moduleVisibility.isEnabled(ModuleId.browse)) {
      return Future<void>.value();
    }
    late final Future<void> starting;
    starting = () async {
      try {
        await startAnimeDownloadService();
      } catch (e, s) {
        // 启动所属的那一代在途中开始关闭：启动按设计停在那一步，不是失败，不记错误日志
        // （与 DatabaseWorkCancelledException 同一口径）。其余一律照记。
        final bool endedWithItsSession =
            e is DatabaseSessionClosedException &&
            session != null &&
            !session.isOpen;
        if (!endedWithItsSession) {
          ErrorLogService.instance.log(
            'AppModel.startAnimeDownloadService',
            e,
            s,
          );
        }
      } finally {
        if (identical(_animeDownloadServiceStarting, starting)) {
          _animeDownloadServiceStarting = null;
          _animeDownloadServiceStartingSession = null;
        }
      }
      // 就绪判据（[isEmbeddedTorrentReady]）随服务启动而变：让读它的 UI 重算。
      notifyListeners();
    }();
    _animeDownloadServiceStartingSession = session;
    return _animeDownloadServiceStarting = starting;
  }

  /// [_animeDownloadServiceStarting] 是替哪一代启动的。
  DatabaseSession? _animeDownloadServiceStartingSession;

  /// 启动番剧下载完成监听。幂等（重复调用不重建）；失败由调用方记日志，不破坏 init。
  /// 生产代码不要直接调：走 [ensureAnimeDownloadServiceRunning]（模块门 + 并发去重）。
  Future<void> startAnimeDownloadService() async {
    if (_animeDownloadService != null) return;
    // 整个启动只认它开始时的这一代：连接只取 `session.database`，偏好仓库只用这里取的
    // 这一份，每个 await 都经 `session.whileOpen`——这一代一开始关闭，启动就停在当时那个
    // await 上，后面的步骤（旧任务迁移、写进程级字段、建服务）不会跑到下一代的库上。已
    // 登记的服务由这一代的关闭收掉。`test/models/download_start_generation_guard_test.dart`
    // 守着这条写法。
    final DatabaseSession session = _requireSession();
    final PreferencesRepository prefs = prefsRepo;
    final Directory baseDir = await session.whileOpen(
      AppPaths.areaDirectory(AppStorageArea.animeDownloads),
    );
    final AnimeDownloadPlanStore store = AnimeDownloadPlanStore(
      baseDir: baseDir,
    );
    _animeDownloadPlanStore = store;

    // 内置引擎宿主：桌面 + Android（iOS 无内置引擎）。默认下载根就在计划目录旁的
    // `content/` 子目录（分类再往下分）；TODO-1961 起用户可在设置里改成任意目录。
    //
    // BUG-1053：这里**只记路径，不建 session**。真正的 libtorrent session 会绑
    // 6881 并起 DHT，对没有下载任务的用户是纯粹的网络噪声（整机延迟）。改由
    // [_ensureEmbeddedTorrentHost] 在第一次真要用后端时懒建；`_tickOnce` 本就
    // 「没有等待中的计划就不建连接」，所以空闲用户永远不会走到那一步。
    //
    // TODO-1961：配置目录不可写/建不出时**回退默认根并记下原因**（设置页显示警告），
    // 绝不静默把下载丢进一个写不进去的目录。默认根本身不预检——它是既有行为，
    // 首次 add 时 prepareCategory 会建，失败路径与改动前逐字节一致。
    final String defaultSaveRoot = await session.whileOpen(
      _resolveDownloadDefaultSaveRoot(),
    );
    String configuredRoot = prefs.downloadSaveRoot.trim();
    if (configuredRoot.isNotEmpty) {
      final DownloadSaveRootIssue? issue = await session.whileOpen(
        checkDownloadSaveRoot(configuredRoot),
      );
      if (issue != null) {
        _downloadSaveRootIssue = issue;
        _downloadSaveRootRejectedPath = configuredRoot;
        configuredRoot = '';
      }
    }
    _embeddedTorrentSaveRoots = resolveTorrentSaveRoots(
      defaultRoot: defaultSaveRoot,
      configuredRoot: configuredRoot,
      history: decodeSaveRootHistory(prefs.downloadSaveRootHistory),
    );
    _embeddedTorrentResumeDir = (await session.whileOpen(
      AppPaths.areaDirectory(
        kAppHostAreas[HostSubsystemArea.torrentFastResume],
      ),
    )).path;
    // 租约跟 resume 同在下载数据根下（数据根迁移时一起搬）；必须在下面第一次
    // 刷新计划 id 之前建好，那次刷新的保留集合才含远程任务。
    final String leaseFile = path.join(baseDir.path, kPeerTorrentLeaseFileName);
    if (_peerTorrentLeases?.file.path != leaseFile) {
      _peerTorrentLeases = PeerTorrentLeaseStore(
        File(leaseFile),
        onChanged: _onPeerTorrentLeasesChanged,
      );
    }

    // schema v78 cut-over 必须先于两个 JSON service 的首次 tick。每个 JSON 文件
    // 事务提交后才归档；崩溃重放依靠稳定 legacy id 幂等，不移动字幕 staging。
    await session.whileOpen(
      _importLegacyVideoDownloads(session, prefs, baseDir),
    );

    // 🔴 顺序不可调换：下面两个 service 的 `..start()` 会**立刻** tick →
    // `_torrentBackendFor` → `_ensureEmbeddedTorrentHost()` → `open()` →
    // `restoreFromResume(restoreIds)` → 剪枝。计划 id 还没加载时那次剪枝的
    // keepIds 会是「空集合」，于是把用户**所有** `.resume` 删光 —— 目标功能
    // （重启后续传/继续做种）被反向实现成一次静默的数据销毁。
    // 兜底见 [pruneResumeFiles] 的 null 哨兵：真被后来的重构调乱顺序，剪枝会
    // 拒绝执行而不是删光；但正确顺序才是第一道防线，别指望兜底。
    await session.whileOpen(_refreshAnimeDownloadPlanIds(store, session));

    _animeDownloadServiceSlot.obtain(
      session,
      () => AnimeDownloadService(
        store: store,
        configProvider: () => effectiveTorrentConfig(prefs.qbConnectionConfig),
        importer: buildAnimeDownloadImporter(session.database),
        // BUG-5387 审查遗留：下载完成后的入库都是后台写手，一律登记成这一代库的后台工作
        // ——换库时关库等它们停稳，它们的 SQL / 网络 / 抽帧随关库中断。
        bookImporter: (AnimeDownloadPlan plan, List<String> paths) =>
            session.database.runBackgroundWork<int?>(
              'torrent.bookImport',
              (DatabaseWorkToken _) => _importDownloadedBooks(plan, paths),
            ),
        // 发现页新内容类型（有声书/游戏）：整包直通发现导入执行器。
        discoveryImporter: (AnimeDownloadPlan plan, List<String> paths) =>
            session.database.runBackgroundWork<DiscoveryImportOutcome?>(
              'torrent.discoveryImport',
              (DatabaseWorkToken _) => _importDiscoveryDownload(plan, paths),
            ),
        // BUG-1206：字幕在下载完成时按包内真实文件名反查补取，不在选种时预下。
        subtitleResolver: JimakuPlanSubtitleResolver(
          apiKeyProvider: () => prefs.jimakuApiKey,
          httpClientFactory: createDownloadHttpClient,
          stagingDirFor: store.subsDirFor,
          defaultContentLanguageProvider: () => prefs.defaultContentLanguage,
        ).resolve,
        // 对时间轴在视频真正下完后做（边下边播那一轮视频还残缺）。
        subtitleAligner: alignDownloadedSubtitle,
        backendFactory: _torrentBackendFor,
        onTick: () {
          // BUG-3577：两轮扫描在工作 isolate 里按序执行，这里只投递。
          final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
          host?.postMaintenanceSweep();
          session.postResourceCallback(
            'torrent.resumeTick',
            _saveEmbeddedTorrentResume,
          );
        },
      )..start(),
    );
    final AnimeDownloadSubscriptionStore subscriptionStore =
        AnimeDownloadSubscriptionStore(baseDir: baseDir);
    _animeDownloadSubscriptionStore = subscriptionStore;
    _animeDownloadSubscriptionServiceSlot.obtain(
      session,
      () => AnimeDownloadSubscriptionService(
        store: subscriptionStore,
        planStore: store,
        configProvider: () => effectiveTorrentConfig(prefs.qbConnectionConfig),
        backendFactory: _torrentBackendFor,
        jimakuApiKeyProvider: () => prefs.jimakuApiKey,
        httpClientFactory: createDownloadHttpClient,
        animeSiteProvider: () => prefs.btSites
            .where(
              (BtSiteConfig site) =>
                  site.enabled &&
                  site.format == BtSiteFormat.nyaa &&
                  site.effectiveDomains.contains(BtSiteDomain.anime),
            )
            .firstOrNull,
      )..start(),
    );

    // TODO-1961-a：上次会话留下的种子在这里接回来（续传 + 继续做种）。
    //
    // BUG-1053 的边界必须守住：**只有真的有种子要恢复时才建 session**。
    // 判据是「resume 目录里有属于现存计划的 .resume 文件」——从没下载过东西的
    // 用户永远没有这种文件，于是永远不建 session、不绑端口、不起 DHT，与
    // BUG-1053 修复后的行为逐字节一致。
    await session.whileOpen(_restoreEmbeddedTorrentSession(store, session));
    await session.whileOpen(_launchVideoDownloadPipeline(session, prefs));
  }

  /// [session] 这一代要下载流水线运行时：先把意图登记在这一代上（见
  /// [_videoDownloadPipelineLaunchSlot]），再经它的队列起第一套。
  Future<void> _launchVideoDownloadPipeline(
    DatabaseSession session,
    PreferencesRepository prefs,
  ) {
    final _VideoDownloadPipelineLaunch launch = _videoDownloadPipelineLaunchSlot
        .obtain(session, () => _VideoDownloadPipelineLaunch(session, prefs));
    return launch.lane.run(() => _startVideoDownloadPipelineRuntime(launch));
  }

  /// 把这一代标成「要下载流水线运行时」并起第一套，不跑下载中心启动的其余步骤。
  @visibleForTesting
  Future<void> launchVideoDownloadPipelineForTesting() =>
      _launchVideoDownloadPipeline(_requireSession(), prefsRepo);

  /// schema v78 cut-over：旧 JSON 任务迁进 [session] 这一代的库。
  Future<void> _importLegacyVideoDownloads(
    DatabaseSession session,
    PreferencesRepository prefs,
    Directory baseDir,
  ) async {
    final QbConnectionConfig config = effectiveTorrentConfig(
      prefs.qbConnectionConfig,
    );
    VideoDownloadBackendIdentity? identity;
    try {
      identity = await session.whileOpen(
        _currentVideoDownloadBackendIdentity(config, prefs),
      );
    } on VideoDownloadBackendUnavailable {
      // Release 包缺少内置引擎时也必须完成迁移并继续启动；新旧任务会在
      // pipeline 中得到可操作的 needsAttention 原因。
      identity = null;
    } on ArgumentError {
      // 未配置可用后端时仍要完成 JSON→Drift 的幂等迁移；任务会保留为
      // needsAttention，而不是让整个下载 runtime 因身份无法构造而启动失败。
      identity = null;
    }
    // 被放弃的那一次（这一代在迁移途中开始关闭）只可能继续写它自己这一代的连接：连接是
    // 上面按 session 取的。它没有登记成库的后台工作（不在取消令牌的 Zone 里），关库不等
    // 它；[FushiDatabase.close] 一开始就封口，此后它的下一条 SQL 抛
    // [DatabaseWorkCancelledException]（不论出自哪里），所在事务没有提交。JSON 在
    // 事务提交之后才归档、迁移按稳定 legacy id 幂等，下一代重跑一遍即可。
    final LegacyVideoDownloadImportReport report = await session.whileOpen(
      VideoDownloadLegacyImporter(
        database: session.database,
        baseDirectory: baseDir,
        torrentMatcher: (LegacyTorrentProbe probe) async {
          final VideoDownloadBackendIdentity? confirmedIdentity = identity;
          if (confirmedIdentity == null) return null;
          // 旧记录自己的分类就是它的事实：拿它去后端核对 hash+title 即可。
          // 不能再要求它等于**当前配置**的分类——用户改一次分类（或升级后默认
          // 分类漂移）会让全部旧任务无法被认领（BUG-1879）。
          final TorrentBackend? backend = _createExactTorrentBackend(config);
          if (backend == null) return null;
          try {
            final List<TorrentSnapshot> snapshots = await session.whileOpen(
              backend.listTorrents(category: probe.category),
            );
            for (final TorrentSnapshot snapshot in snapshots) {
              if (snapshot.hash.toLowerCase() ==
                      probe.torrentHash.toLowerCase() &&
                  snapshot.name.trim() == probe.title.trim()) {
                return LegacyTorrentBinding(
                  torrentHash: snapshot.hash.toLowerCase(),
                  title: snapshot.name,
                  category: probe.category,
                  backendKind: confirmedIdentity.kind,
                  backendProfileId: confirmedIdentity.profileId,
                  fingerprint: confirmedIdentity.fingerprint,
                  backendTaskId: snapshot.hash.toLowerCase(),
                  observedSavePath: snapshot.savePath,
                );
              }
            }
            return null;
          } finally {
            backend.close();
          }
        },
        // 旧订阅 JSON 没有可同时核对的 torrent hash/title/category，不能仅因
        // “当前恰好配置了一个后端”就把它接管。Importer 会保留记录、禁用并标成
        // needsAttention，等待用户明确重新确认实例与严格版本规则。
        subscriptionBackendResolver: null,
      ).importAll(),
    );
    for (final LegacyImportIssue issue in report.issues) {
      ErrorLogService.instance.log(
        'AppModel.videoDownloadLegacyImport.${issue.kind.name}',
        '${issue.fileName}: ${issue.message}',
        StackTrace.current,
      );
    }
  }

  Future<VideoDownloadBackendIdentity> _currentVideoDownloadBackendIdentity(
    QbConnectionConfig config,
    PreferencesRepository prefs,
  ) async {
    final String resolved = config.resolveBackend(
      embeddedSupported: _supportsEmbeddedTorrent(),
    );
    final String installationId = await prefs
        .ensureVideoDownloadEmbeddedInstallationId();
    return buildVideoDownloadBackendIdentity(
      config: config,
      resolvedBackend: resolved,
      embeddedInstallationId: installationId,
      embeddedAvailable:
          resolved != QbConnectionConfig.backendEmbedded ||
          isEmbeddedTorrentReady,
    );
  }

  /// 当前新任务的落点：后端实例身份 + 此刻设置里的投放分类。UI 只保存此快照，
  /// 流水线执行时还会再次对比 kind/profile/fingerprint，配置切换后不会被另一
  /// 实例隐式接管；分类则被快照进任务行，之后该任务始终用自己那一份，不再与
  /// 当前设置比较（BUG-1879）。
  ///
  /// 这里**只暴露落点**：裸身份没有「往哪投」，曾经的
  /// `currentVideoDownloadBackendIdentity()` 让调用方能拿到一个缺分类的落点，
  /// 已随 BUG-1879 一并删除，别再加回来。
  Future<VideoDownloadBackendTarget> currentVideoDownloadBackendTarget() async {
    final QbConnectionConfig config = effectiveTorrentConfig(
      prefsRepo.qbConnectionConfig,
    );
    return VideoDownloadBackendTarget(
      identity: await _currentVideoDownloadBackendIdentity(config, prefsRepo),
      category: config.category,
    );
  }

  /// 就绪的下载后端名（`embedded` / `qbittorrent`），null = 本机没配好。
  ///
  /// 下载页「添加任务」、发现页推送与互联 host 的代下载能力位共用这一个判据
  /// （`torrentBackendReady` 只是它的 bool 视图）。「地址非空」不够：
  /// [buildVideoDownloadBackendIdentity] 用 [normalizeQbBackendAddress] 解析身份，
  /// 它要求 http/https scheme + 非空 host，而 qb 用户最常见的手输形式恰恰是
  /// `127.0.0.1:8080`；两套判据一松一严时「非空」会放行 → 落库 → 身份解析抛
  /// ArgumentError → 调用方当「未配置」再弹一次配置引导，用户出不去。
  String? get readyVideoDownloadBackend {
    final QbConnectionConfig config = effectiveTorrentConfig(
      qbConnectionConfig,
    );
    if (config.backend == QbConnectionConfig.backendFushiHost) {
      // 选了互联设备就只认它：没选定设备 = 没配好，不悄悄退回本机引擎。
      return config.isConfigured ? QbConnectionConfig.backendFushiHost : null;
    }
    if (isEmbeddedTorrentReady &&
        config.backend != QbConnectionConfig.backendQbittorrent) {
      return QbConnectionConfig.backendEmbedded;
    }
    return normalizeQbBackendAddress(config.baseUrl).isNotEmpty
        ? QbConnectionConfig.backendQbittorrent
        : null;
  }

  /// 互联 host 的代下载 / 订阅面（设计 §3.3）：对端交来的任务投进本机管线。
  /// 全部按闭包现取——管线是 fire-and-forget 起来的，host 可能先绑上端口。
  late final AppDownloadHost appDownloadHost = AppDownloadHost(
    database: () => database,
    pipeline: () => _videoDownloadPipelineService,
    backendTarget: currentVideoDownloadBackendTarget,
    readyBackend: () => readyVideoDownloadBackend,
    targetSourceId: _defaultVideoDownloadSourceId,
    resourceRegistry: () => _videoResourceRegistry,
    subscriptionService: () => _videoDownloadSubscriptionService,
  );

  /// 对端代下载的视频落地来源：用户选的默认受管来源，没选就取第一个可用的
  /// （与手动添加任务对话框的默认值同一规则）；一个都没有 → null。
  Future<int?> _defaultVideoDownloadSourceId() async {
    final List<MediaSourceRow> sources = await getManagedVideoDownloadSources();
    final int? preferred = prefsRepo.videoDownloadTargetSourceId;
    if (preferred != null &&
        sources.any((MediaSourceRow s) => s.id == preferred)) {
      return preferred;
    }
    return sources.firstOrNull?.id;
  }

  /// `/api/jobs` ASR / 字幕任务的 `videoId`（+ 播放列表集下标 [episodeIndex]）→ 本机
  /// 视频文件（host 库）。按集取文件与播放端点同一判据（[videoBookEpisodePath]）。
  Future<String?> _resolveHostVideoPath(
    String videoId, {
    int episodeIndex = 0,
  }) async {
    final VideoBookRow? row = await VideoBookRepository(
      database,
    ).getByBookUid(videoId);
    if (row == null) return null;
    final String? path = videoBookEpisodePath(
      videoPath: row.videoPath,
      playlistJson: row.playlistJson,
      episodeIndex: episodeIndex,
    );
    if (path == null) return null;
    // ASR 要本机读得到媒体（网络流 / .strm 没有）；DVD title 经 dvdvideo demuxer 读。
    return await hasLocalMediaFile(path) ? path : null;
  }

  /// `/api/jobs` 字幕任务的 (`videoId`, `discTitle`) → 那一行所在蓝光盘上那条 title 的
  /// 成员路径（远端原盘会话里库中没有行的 title）。判据是 [videoBookDiscTitlePath]，
  /// 与 fushi_server 同一份。
  Future<String?> _resolveHostDiscTitlePath(
    String videoId,
    String discTitle,
  ) async {
    final VideoBookRow? row = await VideoBookRepository(
      database,
    ).getByBookUid(videoId);
    if (row == null) return null;
    final String? path = videoBookDiscTitlePath(
      videoPath: row.videoPath,
      discTitle: discTitle,
    );
    if (path == null) return null;
    return await hasLocalMediaFile(path) ? path : null;
  }

  /// 只暴露当前设备可访问的本地受管视频来源，供发现页新任务/订阅选择。
  Future<List<MediaSourceRow>> getManagedVideoDownloadSources() async {
    final List<MediaSourceRow> sources = await database.getMediaSourcesByKind(
      'video',
    );
    return sources
        .where(
          (MediaSourceRow source) =>
              source.transport == 'local' &&
              path.isAbsolute(source.rootPath) &&
              Directory(source.rootPath).existsSync(),
        )
        .toList(growable: false);
  }

  TorrentBackend? _createExactTorrentBackend(QbConnectionConfig config) {
    final String resolved = config.resolveBackend(
      embeddedSupported: _supportsEmbeddedTorrent(),
    );
    if (resolved == QbConnectionConfig.backendEmbedded) {
      return _embeddedTorrentBackendProxy(config);
    }
    if (resolved == QbConnectionConfig.backendFushiHost) {
      return _remoteFushiTorrentBackend(config);
    }
    if (config.baseUrl.trim().isEmpty) return null;
    return QbTorrentBackend(
      QBittorrentClient(
        baseUrl: config.baseUrl,
        username: config.username,
        password: config.password,
      ),
      trackerSubscriptionService: _trackers,
      autoAddTrackerSubscription: config.autoAddTrackerSubscription,
      trackerSubscriptionUrl: config.trackerSubscriptionUrl,
    );
  }

  /// 起 [launch] 那一代的下载流水线运行时（已有一套就什么都不做）。只经
  /// `launch.lane` 调用：同一代里的启动与重建一次只跑一个。
  ///
  /// 两段：先异步准备不握连接的来源 client（[prepareVideoDownloadProviders]），再在
  /// [OwnedSlot.obtain] 的工厂里**同步**构造握连接的全部对象——登记被拒（准备途中这一代
  /// 开始关闭）时工厂不会执行，准备好的 client 当场关掉，什么都不留。
  Future<void> _startVideoDownloadPipelineRuntime(
    _VideoDownloadPipelineLaunch launch,
  ) async {
    if (_videoDownloadPipelineRuntime != null) return;
    final DatabaseSession session = launch.session;
    final PreferencesRepository prefs = launch.prefs;
    final Future<VideoDownloadProviderSet> preparing =
        prepareVideoDownloadProviders(prefs);
    final VideoDownloadProviderSet providers;
    try {
      providers = await session.whileOpen(preparing);
    } on DatabaseSessionClosedException {
      // 这一代在准备途中开始关闭：还在路上的那批 client 没人要了，落地后当场关。
      unawaited(
        preparing.then<void>(
          (VideoDownloadProviderSet abandoned) => abandoned.close(),
          onError: (Object _, StackTrace _) {},
        ),
      );
      rethrow;
    }
    bool adopted = false;
    final VideoDownloadPipelineRuntime runtime;
    try {
      runtime = _videoDownloadPipelineRuntimeSlot.obtain(session, () {
        final VideoDownloadPipelineRuntime built =
            _buildVideoDownloadPipelineRuntime(session, prefs, providers);
        adopted = true;
        return built;
      });
    } finally {
      if (!adopted) providers.close();
    }
    // 钩子之前入库的任务里的 CD 从没交过：启动补交一遍（幂等，已覆盖的目录不再登记）。
    unawaited(_replayReleaseAudioHandOff(runtime.pipeline));
    // 上次没跑完的「转录后入库」任务从断点续跑（转录进度落在 ASR 服务自己的
    // 任务目录里）。没有 ASR 的平台不建队列。
    if (isAsrSupported) unawaited(audiobookTranscribeImportQueue.load());
    // BrowsePage may have rendered while this fire-and-forget runtime was
    // still starting. Publish the new service identity so its cached resource
    // dependencies are rebuilt instead of remaining permanently unavailable.
    notifyListeners();
  }

  /// 下载流水线运行时的外部来源 client（资源站 + 字幕站），按 [prefs] 当时的配置建。
  /// 不碰数据库。中途失败时已建好的那一半当场关掉。
  @protected
  @visibleForTesting
  Future<VideoDownloadProviderSet> prepareVideoDownloadProviders(
    PreferencesRepository prefs,
  ) async {
    final List<TorznabIndexerConfig> torznabIndexers =
        prefs.videoResourceTorznabConfigs;
    // 没有内置 BT 站：资源来源只有用户添加的 BT 站（每个启用站点一个 provider，
    // 装配点在引擎 createBtSiteResourceProviders，与无头服务端同一份）和 Torznab。
    // 改站点配置走 [setBtSites]，它会重建整条运行时。Torznab 没有启用的索引器
    // 就不是一个源，判据见 [torznabHasEnabledIndexer]（BUG-2818）。
    final List<VideoResourceProvider> resourceProviders =
        <VideoResourceProvider>[];
    try {
      resourceProviders.addAll(
        await createBtSiteResourceProviders(
          prefs.btSites,
          createDownloadHttpClient,
        ),
      );
      if (torznabHasEnabledIndexer(torznabIndexers)) {
        resourceProviders.add(
          TorznabClient(
            indexers: torznabIndexers,
            client: await createDownloadHttpClient(),
            closesClient: true,
          ),
        );
      }
      // 字幕来源的装配判据在 [createConfiguredVideoSubtitleProviders] 一处（浏览器
      // 扩展的查字幕桥用的是同一份工厂，不再自己判「哪家算配好了」）。
      final List<VideoSubtitleProvider> subtitleProviders =
          await createConfiguredVideoSubtitleProviders(
            prefs: prefs,
            httpClientFactory: createDownloadHttpClient,
            supportRootProvider: AppPaths.supportRootDirectory,
          );
      return VideoDownloadProviderSet(
        resources: VideoResourceRegistry(resourceProviders),
        subtitles: VideoSubtitleRegistry(subtitleProviders),
      );
    } catch (_) {
      VideoResourceRegistry(resourceProviders).close();
      rethrow;
    }
  }

  /// 构造 [session] 这一代的整套下载流水线运行时。**同步**，只在
  /// [_videoDownloadPipelineRuntimeSlot] 的 `obtain` 工厂里调用；连接只取
  /// `session.database`、偏好只用 [prefs]。中途抛错时已建好的部分逆序收掉，不留半套。
  VideoDownloadPipelineRuntime _buildVideoDownloadPipelineRuntime(
    DatabaseSession session,
    PreferencesRepository prefs,
    VideoDownloadProviderSet providers,
  ) {
    final FushiDatabase db = session.database;
    // 已建好、还没交给运行时对象的部分：后面的构造抛错时逆序收掉。
    final List<void Function()> undo = <void Function()>[];
    try {
      return _assembleVideoDownloadPipelineRuntime(
        session,
        db,
        prefs,
        providers,
        undo,
      );
    } catch (_) {
      for (final void Function() step in undo.reversed) {
        step();
      }
      rethrow;
    }
  }

  /// [_buildVideoDownloadPipelineRuntime] 的构造本体；每建好一个要收尾的对象就把它的收尾
  /// 记进 [undo]。
  VideoDownloadPipelineRuntime _assembleVideoDownloadPipelineRuntime(
    DatabaseSession session,
    FushiDatabase db,
    PreferencesRepository prefs,
    VideoDownloadProviderSet providers,
    List<void Function()> undo,
  ) {
    final VideoResourceRegistry resources = providers.resources;
    final VideoSubtitleRegistry subtitles = providers.subtitles;
    final String configuredTmdbKey =
        prefs.getPref(kVideoScraperTmdbApiKeyPref, defaultValue: '') as String;
    final String preferredLanguage = prefs.jimakuDefaultLanguage.trim();
    final VideoSubtitleBackfillService backfill = VideoSubtitleBackfillService(
      registry: subtitles,
      subtitleAligner: alignDownloadedSubtitle,
      preferredLanguages: <String>[
        if (preferredLanguage.isNotEmpty) preferredLanguage,
      ],
      defaultContentLanguage: prefs.defaultContentLanguage,
      // 真下载前由 AI 在候选里挑先下哪几条；提供商每次调用时现解析，未指派 / 失败
      // 都退回本地顺序（见 aiSubtitleBackfillReorder）。
      aiReorder: aiSubtitleBackfillReorder(
        resolveProvider: () => resolveVideoSearchAiProvider(prefs),
      ),
    );
    final VideoSourceScrapeCoordinator scrape = VideoSourceScrapeCoordinator(
      database: db,
      config: VideoSourceScrapeGlobalConfig.fromPreferences(
        prefs,
        resolvedTmdbApiKey: resolveTmdbApiKey(configuredTmdbKey),
        uiLocaleTag: appLocale.toLanguageTag(),
      ),
      // 下载导入后的刮削同样走离线标题索引 + Fribb id 接力（默认关是为了单测不联网）。
      enableOfflineTitleIndex: true,
      // 歧义 / 查无交 AI 协助；顾问每次现取指派，未指派时完全不问 AI。判定缓存
      // 按能力键分，这个协调器终身持有也不会沿用换提供商之前的结论。
      aiIdentityAdvisor: PreferencesAiVideoIdentityAdvisor(prefs),
      // 刮削完成 → 给仍缺字幕的视频补字幕。刮削是全仓唯一解析出规范身份
      // （AniDB 主身份 + TMDB/AniList crossref + 原名）的地方，而字幕准确率几乎完全取决于身份准不准
      // ——不接这一刀，播放页只能拿文件名里的中文译名去 AniList 现猜。
      onWorkScraped: _backfillSubtitlesForScrapedWork,
    );
    undo.add(scrape.close);
    final VideoDownloadBackendCache backend = VideoDownloadBackendCache();
    undo.add(backend.close);
    final VideoDownloadPipelineService pipeline = VideoDownloadPipelineService(
      database: db,
      resourceRegistry: resources,
      subtitleRegistry: subtitles,
      subtitleAligner: alignDownloadedSubtitle,
      preferredSubtitleLanguages: <String>[
        if (preferredLanguage.isNotEmpty) preferredLanguage,
      ],
      defaultContentLanguage: prefs.defaultContentLanguage,
      // 按作品的字幕语言：读字幕工作台 / AI 下载写的每系列记忆，键与导入落库的
      // 合集名同源；没记过就走上面的全局默认语言链。
      subtitleLanguageResolver: _resolveVideoDownloadSubtitleLanguage,
      // 现读偏好：设置里一改，还没拿到文件表的任务就按新值跳过特典。
      skipDownloadExtras: () => prefs.videoDownloadSkipExtras,
      backendResolver: (VideoDownloadJobRow job) =>
          _resolveVideoDownloadBackend(job, prefs, backend),
      scrapeCoordinator: scrape,
      onBackendTaskAdded: (VideoDownloadJobRow job) =>
          session.runResourceCallback<void>(
            (SessionCallback callback) =>
                _checkpointEmbeddedVideoDownload(job, callback),
          ),
      // 手动添加任务（下载页「添加任务」）：非视频内容整包交发现导入执行器
      // 按域入库；.torrent 元数据落 app 目录随任务持久化。
      discoveryImporter: (DiscoveryMediaKind kind, List<String> paths) =>
          discoveryImportExecutor.importPaths(kind, paths),
      // 「只下载」有声书（CoreAudio/TMW 合集单卷）下完：同样交执行器分类——
      // 只有音频 → 转录后入库队列（开关关 / 本机无 ASR 时什么也不做，任务
      // 面板的「配对」入口照旧）。
      onDownloadOnlyCompleted: _onDownloadOnlyCompleted,
      manualTorrentDirectory: Directory(
        kAppHostAreas[HostSubsystemArea.manualTorrents].pathUnder(
          appDirectory.path,
        ),
      ),
      updateFeed: updateFeedService,
      // 目标来源被删的任务重试时改绑到默认下载来源（BUG-2755）。
      defaultTargetSourceId: _defaultVideoDownloadSourceId,
      // 下载的原盘入库后补盘面图，与扫描导入同一份（BUG-4245）。
      onDiscCollectionImported: (int collectionId, String discRootPath) =>
          applyBlurayDiscCollectionArtwork(db, collectionId, discRootPath),
      // 发布里随附的 CD / OST 交给音乐库（下载入库不走来源扫描，否则视频来源没开
      // 自动扫描时这些音频永远进不了音乐库）。
      onReleaseAudioImported: (MediaSourceRow source, List<String> audio) =>
          adoptDownloadedReleaseAudio(
            db: db,
            intake: MusicAudioIntake(db),
            source: source,
            audioPaths: audio,
          ),
      // 补搬走的外挂件里，早先被误收成「歌」的整片外挂音轨：重扫所在音乐来源对账掉。
      onReleaseCompanionsRelocated: (List<String> movedFrom) =>
          rescanMusicSourcesOfMovedFiles(
            db: db,
            movedFromPaths: movedFrom,
            rescan: (MediaSourceRow source) => SourceLibraryScanner(
              db,
              transcribeAudiobook: null,
            ).scan(source),
          ),
    )..start();
    undo.add(() => unawaited(pipeline.dispose()));
    final VideoDownloadJobsKeepAliveBinding keepAlive =
        VideoDownloadJobsKeepAliveBinding(db.watchVideoDownloadJobs());
    undo.add(() => unawaited(keepAlive.dispose()));
    final VideoDownloadSubscriptionService subscriptions =
        VideoDownloadSubscriptionService(
          database: db,
          resourceRegistry: resources,
          enqueue: pipeline.enqueue,
          autoDisableAfterDays: () =>
              readVideoDownloadSubscriptionAutoDisableDays(prefs),
        )..start();
    undo.add(() => unawaited(subscriptions.dispose()));
    // 下载那一刻没搜到字幕的分集，过几小时再找（连载番字幕常晚一两天上传）。
    // 起管线时立刻看一轮：移动端很少连续前台 30 分钟，只靠周期首轮基本触发不到。
    final Timer subtitleRetryTimer = startDownloadSubtitleRetryLoop(
      () => unawaited(_retryDownloadSubtitles(db, backfill)),
    );
    return VideoDownloadPipelineRuntime(
      pipeline: pipeline,
      subscriptions: subscriptions,
      keepAlive: keepAlive,
      subtitleBackfill: backfill,
      providers: providers,
      scrape: scrape,
      backend: backend,
      subtitleRetryTimer: subtitleRetryTimer,
      drainTimeout: () => session.drainTimeout,
    );
  }

  Future<void> _replayReleaseAudioHandOff(
    VideoDownloadPipelineService pipeline,
  ) async {
    try {
      await pipeline.replayReleaseAudioHandOff();
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel.replayReleaseAudioHandOff',
        e,
        stack,
      );
    }
  }

  /// 每系列字幕语言记忆（`jimaku_pref_langs`）按键查；空串 / 没记过 → null。
  ///
  /// 键的两个来源必须同源：刮削后补字幕用合集行的名字，下载管线用
  /// [VideoDownloadSubtitleLanguageQuery.seriesKey]（= 导入阶段将要落库的合集名）。
  String? _seriesSubtitleLanguage(String seriesKey) {
    final String code =
        prefsRepo.jimakuPreferredLanguages[seriesKey]?.trim() ?? '';
    return code.isEmpty ? null : code;
  }

  /// 下载管线字幕阶段的按作品语言解析器（见 [VideoDownloadPipelineService]）。
  ///
  /// 记忆键有两套写入方：字幕工作台按**合集名**写（= [VideoDownloadSubtitleLanguageQuery.seriesKey]），
  /// 播放页单集字幕对话框按**搜索词**写（`subtitle.part.dart`，下载导入的系列
  /// 通常就是裸标题）。两把钥匙都试，先合集名再裸标题；都没记过才回 null。
  String? _resolveVideoDownloadSubtitleLanguage(
    VideoDownloadSubtitleLanguageQuery query,
  ) =>
      _seriesSubtitleLanguage(query.seriesKey) ??
      _seriesSubtitleLanguage(query.title.trim().toLowerCase());

  /// 刮完一个作品 → 给它仍缺字幕的成员各补一条（BUG-1698）。
  ///
  /// 三道自然闸门，任何一道不满足就整个静默跳过（这是刮削的下游增值，不该有
  /// 存在感）：偏好关了 / 没配任何在线字幕来源 / 该视频已经有字幕。
  ///
  /// 逐条串行而不是并发：一次刮削可能带来整季十几集，并发打同一个字幕站是滥用；
  /// 而且这条路径本来就跑在刮削的后台任务里，没人在等它。
  Future<void> _backfillSubtitlesForScrapedWork(
    VideoScrapedWorkNotice notice,
  ) async {
    if (!videoSubtitleBackfillAfterScrape) return;
    final VideoSubtitleBackfillService? service = _videoSubtitleBackfillService;
    // provider 一个都没配时 registry 是空的，搜了也只会得到空结果——别为此
    // 探一堆视频时长。
    if (service == null || service.registry.providers.isEmpty) return;

    await backfillScrapedWorkSubtitles(
      database: database,
      service: service,
      notice: notice,
      seriesLanguage: _seriesSubtitleLanguage,
    );
  }

  /// 外部来源、凭据、字幕语言或网络代理变化后重建 provider runtime。持久任务
  /// 和订阅均留在 Drift；旧 worker 先释放 lease/连接，再由新配置立即对账恢复。
  ///
  /// BUG-1738：门闩看「这一代要不要运行时」（意图，[_videoDownloadPipelineLaunchSlot]）
  /// 而不是 service 是否存在（结果）——后者会把「上次重启失败」冻结成永久死亡。重启失败
  /// 记日志后返回，运行时槽位空着，但意图还在，下一次设置变更就能救活。
  ///
  /// 重建排在这一代的队列里（[SessionLane]）：并发的两次设置变更先后各重建一次，后一次
  /// 一定用上最新配置，不会各建一套。这一代在重建途中开始关闭时，重建停在当时那个 await
  /// 上，不会在正在关的连接上再建一套。
  Future<void> reloadVideoDownloadPipelineRuntime() async {
    // 查字幕（工作台 / 扩展桥）那套按需建的 registry 必须先作废，且**在 wanted
    // 门闩之前**：关掉下载模块的用户永远不满足门闩，但他改 Jimaku key /
    // OpenSubtitles 配置时同样得立刻用上新凭据（这里是所有字幕来源设置项的共同
    // 汇合点）。
    _disposeOnDemandSubtitleRegistry();
    final _VideoDownloadPipelineLaunch? launch =
        _videoDownloadPipelineLaunchSlot.valueOrNull;
    if (launch == null) return;
    final DatabaseSession session = launch.session;
    await launch.lane.run(() async {
      // 旧 worker 的收尾不受这一代关闭打断：必须等它真的放掉 lease / 连接。
      await _videoDownloadPipelineRuntimeSlot.release();
      if (!session.isOpen) return;
      notifyListeners();
      try {
        await _startVideoDownloadPipelineRuntime(launch);
      } catch (e, stack) {
        // 这一代在重建途中开始关闭：不是失败（见 [ensureAnimeDownloadServiceRunning]）。
        if (e is DatabaseSessionClosedException && !session.isOpen) return;
        ErrorLogService.instance.log(
          'AppModel.reloadVideoDownloadPipelineRuntime',
          e,
          stack,
        );
      }
      notifyListeners();
    });
  }

  Future<VideoDownloadBackendBinding?> _resolveVideoDownloadBackend(
    VideoDownloadJobRow job,
    PreferencesRepository prefs,
    VideoDownloadBackendCache cache,
  ) async {
    final QbConnectionConfig config = effectiveTorrentConfig(
      prefs.qbConnectionConfig,
    );
    final VideoDownloadBackendIdentity identity;
    try {
      identity = await _currentVideoDownloadBackendIdentity(config, prefs);
    } on VideoDownloadBackendUnavailable catch (error) {
      throw VideoDownloadPipelineActionRequired(error.message);
    }
    final String cacheKey =
        '${encodeQbConnectionConfig(config)}\u0000'
        '${identity.fingerprint}';
    final TorrentBackend? backend = cache.resolve(
      cacheKey,
      () => _createExactTorrentBackend(config),
    );
    if (backend == null) return null;
    final List<VideoDownloadPathMapping> mappings =
        downloadPathMappingsForProfile(identity.profileId);
    return VideoDownloadBackendBinding(
      backend: backend,
      identity: identity,
      pathMappings: mappings,
    );
  }

  /// TODO-1961-c+d：下载内容改名 / 移动（引擎侧动，做种不断；库路径同步迁移）。
  ///
  /// 后端工厂复用 [_torrentBackendFor]，所以内置引擎与外接 qb 两条路都走得通；
  /// 库迁移走 [VideoBookRepository.applyDownloadRelocation]。两步的原子性由
  /// [DownloadRelocateService] 保证（引擎失败则库不动）。
  ///
  /// 后端坐标 ↔ 本机坐标走当前后端配置档的下载路径映射（BUG-3539），与下载
  /// 流水线是同一份契约。
  DownloadRelocateService get downloadRelocateService =>
      DownloadRelocateService(
        backendFactory: () => _torrentBackendFor(
          effectiveTorrentConfig(prefsRepo.qbConnectionConfig),
        ),
        pathMappings: () async {
          final VideoDownloadBackendIdentity identity =
              await _currentVideoDownloadBackendIdentity(
                effectiveTorrentConfig(prefsRepo.qbConnectionConfig),
                prefsRepo,
              );
          return downloadPathMappingsForProfile(identity.profileId);
        },
        applyRelocation: (DownloadRelocation relocation) =>
            VideoBookRepository(database).applyDownloadRelocation(relocation),
      );

  /// 视频库「整理文件名」（反馈 ZDYNkAP3Ln）：按刮削资料改文件名，做种的文件
  /// 走同一个下载后端（[_torrentBackendFor]）在引擎侧改名，路径映射与
  /// [downloadRelocateService] 同一份契约。确定不可能有种子时不接后端（判据见
  /// [videoFilenameOrganizeShouldConsultBackend]：商店合规无下载中心、内置引擎
  /// 一个种子都没有、外接 qb 没配地址）。
  VideoFilenameOrganizeService get videoFilenameOrganizeService {
    final QbConnectionConfig config = effectiveTorrentConfig(
      prefsRepo.qbConnectionConfig,
    );
    final bool consult = videoFilenameOrganizeShouldConsultBackend(
      downloadsAvailable: StoreRestrictedCapability.downloads.isAvailable,
      embeddedSelected:
          config.resolveBackend(
            embeddedSupported: _supportsEmbeddedTorrent(),
          ) ==
          QbConnectionConfig.backendEmbedded,
      embeddedSessionAlive: _embeddedTorrentHost != null,
      embeddedHasResumeFiles: _embeddedTorrentHasResumeFiles(),
      qbBaseUrl: config.baseUrl,
      remoteHostSelected: config.backend == QbConnectionConfig.backendFushiHost,
    );
    return VideoFilenameOrganizeService(
      database: database,
      backendFactory: consult ? () => _torrentBackendFor(config) : null,
      pathMappings: () async {
        final VideoDownloadBackendIdentity identity =
            await _currentVideoDownloadBackendIdentity(
              effectiveTorrentConfig(prefsRepo.qbConnectionConfig),
              prefsRepo,
            );
        return downloadPathMappingsForProfile(identity.profileId);
      },
    );
  }

  /// 内置引擎的 fast-resume 目录里有没有种子（同步、只看文件名，不建 session）。
  bool _embeddedTorrentHasResumeFiles() {
    final String? resumeDir = _embeddedTorrentResumeDir;
    if (resumeDir == null) return false;
    try {
      return Directory(resumeDir)
          .listSync(followLinks: false)
          .any(
            (FileSystemEntity e) =>
                e is File &&
                e.path.endsWith(kEmbeddedTorrentFastResumeExtension),
          );
    } on FileSystemException {
      return false;
    }
  }

  /// 后端配置档 [profileId]（任务行 `backendProfileId`）的显式下载路径映射。
  /// 任务的后端坐标只能用它**自己那台后端**的映射解释，不能用当前设置的。
  List<VideoDownloadPathMapping> downloadPathMappingsForProfile(
    String? profileId,
  ) => videoDownloadPathMappingsForProfile(
    prefsRepo.videoDownloadBackendPathMappings,
    profileId,
  );

  /// 算出 resume 的保留集合（计划 + [db] 里未完成的内置引擎任务 + 远程租约）。只读、不写
  /// 任何字段：写 [_animeDownloadPlanIds] 的是两类调用方各自的那一层——启动流程的
  /// [_refreshAnimeDownloadPlanIds]、资源回调的 [_refreshAnimeDownloadPlanIdsInCallback]。
  /// [db] 由调用方按自己握的那一代给，这里不读「当前的库」。
  Future<Set<String>> _loadAnimeDownloadKeepIds(
    AnimeDownloadPlanStore store,
    FushiDatabase db,
  ) async {
    final List<AnimeDownloadPlan> plans = await store.loadAll();
    final PeerTorrentLeaseStore? leases = _peerTorrentLeases;
    final Set<String> resumeIds = await loadEmbeddedTorrentResumeIds(db);
    final Set<String> leased = leases == null
        ? const <String>{}
        : await leases.hashes();
    return <String>{
      for (final AnimeDownloadPlan plan in plans) plan.id.toLowerCase(),
      ...resumeIds,
      ...leased,
    };
  }

  /// 启动 / 恢复流程里刷新 [_animeDownloadPlanIds]（resume 剪枝的真相源）并返回它。
  /// 返回值非空：调用过一次之后哨兵就不再是 null。
  ///
  /// [session] 这一代在读的途中开始关闭就抛 [DatabaseSessionClosedException]、不写字段
  /// ——上一代读到一半的集合不会晚到一步盖掉下一代刚算好的那份（盖掉 = 下一次剪枝按旧
  /// 集合删 resume）。
  Future<Set<String>> _refreshAnimeDownloadPlanIds(
    AnimeDownloadPlanStore store,
    DatabaseSession session,
  ) async {
    final Set<String> ids = await session.whileOpen(
      _loadAnimeDownloadKeepIds(store, session.database),
    );
    _animeDownloadPlanIds = ids;
    return ids;
  }

  /// 这一代的资源在存活期内发出的回调里刷新 [_animeDownloadPlanIds] 并返回它：读
  /// [callback] 那一代的库、跑到底，这一代关闭途中也照常提交——紧接着的数据根迁移 / 退出
  /// 落盘按这份集合剪枝，少刷一次就会把刚投递的任务的 resume 剪掉。那一代的关闭等它落地
  /// 之后才算关完，下一代在那之后才打开，所以不会盖掉下一代的集合；万一那一代已经关完
  /// （排空超过了退出上限），只返回、不写字段。
  Future<Set<String>> _refreshAnimeDownloadPlanIdsInCallback(
    AnimeDownloadPlanStore store,
    SessionCallback callback,
  ) async {
    final Set<String> ids = await _loadAnimeDownloadKeepIds(
      store,
      callback.database,
    );
    if (!callback.sessionClosed) _animeDownloadPlanIds = ids;
    return ids;
  }

  /// 租约一变就并进保留集合（新租约同步并入，不等下一轮 tick 的刷新——其间的
  /// 周期 resume 快照会把刚交来的远程任务剪掉）；撤销的租约随后台刷新移出。
  void _onPeerTorrentLeasesChanged(Set<String> hashes) {
    final Set<String>? ids = _animeDownloadPlanIds;
    // null 是「还没加载过」的哨兵，不能被局部集合顶掉（见字段注释）。
    if (ids != null) _animeDownloadPlanIds = <String>{...ids, ...hashes};
    final AnimeDownloadPlanStore? store = _animeDownloadPlanStore;
    // 租约表是进程级的，变更可能落在两代之间：没有开着的一代就没有可读的任务表，下一代
    // 启动时会整份重算。有开着的一代时，这次刷新是它名下的回调：中途这一代开始关闭也跑完，
    // 出错进这一代的错误出口。
    final DatabaseSession? session = _session;
    if (store != null && session != null && session.isOpen) {
      session.postResourceCallback(
        'torrent.leaseKeepIds',
        (SessionCallback callback) =>
            _refreshAnimeDownloadPlanIdsInCallback(store, callback),
      );
    }
  }

  /// 借给已配对设备的 BT 引擎（互联 host 的 `/api/torrent-engine`）。
  late final AppPeerTorrentEngine appPeerTorrentEngine = AppPeerTorrentEngine(
    leases: () => _peerTorrentLeases,
    roots: _peerTorrentRoots,
    backend: _peerLendableTorrentBackend,
    traits: _peerLendableTorrentTraits,
  );

  /// 可借出的本机下载配置：本机自己借别人的引擎（`fushi_host`）时不转借，不做
  /// 多跳链（对端绕一圈回到这里，租约、路径白名单都对不上）。
  QbConnectionConfig? _peerLendableTorrentConfig() {
    final QbConnectionConfig config = effectiveTorrentConfig(
      prefsRepo.qbConnectionConfig,
    );
    final String resolved = config.resolveBackend(
      embeddedSupported: _supportsEmbeddedTorrent(),
    );
    return resolved == QbConnectionConfig.backendFushiHost ? null : config;
  }

  TorrentBackend? _peerLendableTorrentBackend() {
    final QbConnectionConfig? config = _peerLendableTorrentConfig();
    return config == null ? null : _createExactTorrentBackend(config);
  }

  /// 可借出后端的只读能力（`/api/pairing` 每次探测都问）：**不建 session**。
  /// 内置引擎的运行期能力位来自 DLL 符号探测，本就不需要 session。
  ({String backend, bool? pause, bool? detail})? _peerLendableTorrentTraits() {
    final QbConnectionConfig? config = _peerLendableTorrentConfig();
    if (config == null) return null;
    final String resolved = config.resolveBackend(
      embeddedSupported: _supportsEmbeddedTorrent(),
    );
    if (resolved == QbConnectionConfig.backendEmbedded) {
      final EmbeddedTorrentHostCapabilities? caps =
          _embeddedTorrentHostCapabilities();
      if (caps == null) return null;
      return (
        backend: resolved,
        pause: caps.supportsPauseControl,
        detail: caps.supportsDetailInfo,
      );
    }
    if (config.baseUrl.trim().isEmpty) return null;
    return (backend: resolved, pause: true, detail: true);
  }

  /// 远程任务允许落盘的根：本机下载根（当前 + 历史）与本地受管视频来源根——对端
  /// 把这些目录挂过去、配一条路径映射，下载就直接进本机的库。
  Future<List<String>> _peerTorrentRoots() async {
    final TorrentSaveRoots? saveRoots = _embeddedTorrentSaveRoots;
    return <String>[
      if (saveRoots != null) ...<String>[saveRoots.active, ...saveRoots.legacy],
      for (final MediaSourceRow source
          in await getManagedVideoDownloadSources())
        source.rootPath,
    ];
  }

  /// 发现页新内容类型（有声书/游戏）种子完成后的入库回调：整包路径交给
  /// [DiscoveryImportExecutor]（分类 → 解压 → 复用各域既有导入原语）。
  /// 返回入库结果（条目数 / 移交转录）；分类不出/解压失败抛 [DiscoveryImportBlockedException]，
  /// service 侧收进 failReason 展示。
  Future<DiscoveryImportOutcome?> _importDiscoveryDownload(
    AnimeDownloadPlan plan,
    List<String> absolutePaths,
  ) async {
    final DiscoveryMediaKind? kind = switch (plan.contentKind) {
      AnimeDownloadPlan.kindAudiobook => DiscoveryMediaKind.audiobook,
      AnimeDownloadPlan.kindGame => DiscoveryMediaKind.game,
      _ => null,
    };
    if (kind == null) return null;
    return discoveryImportExecutor.importPaths(kind, absolutePaths);
  }

  /// 发现页自动导入执行器（懒建；域导入器全接生产原语）。
  /// 域导入器握着这一代的连接与游戏库仓储：随这一代丢弃。
  DiscoveryImportExecutor get discoveryImportExecutor =>
      _discoveryImportExecutorSlot.obtain(
        _ownerScope,
        () => DiscoveryImportExecutor(
          // 包里有几份字幕时挑学习语言的那份（全 app 只有日语，与视频 sidecar 同源）。
          subtitleLangCode: kLearningLanguageCode,
          importers: buildProductionDiscoveryImporters(
            db: database,
            srtBookRepo: SrtBookRepository(database),
            audiobookRepo: AudiobookRepository(database),
            galgameRepo: galgameRepo,
            transcribeAudiobook: _transcribeDiscoveryAudiobook,
          ),
        ),
      );
  late final OwnedSlot<DiscoveryImportExecutor> _discoveryImportExecutorSlot =
      OwnedSlot<DiscoveryImportExecutor>(
        'discoveryImportExecutor',
        (DiscoveryImportExecutor _) {},
      );

  /// 有声书「转录后入库」队列（懒建，app 生命周期常驻；落盘在数据库目录旁，
  /// 重启后未完成的任务从断点续跑）。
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
              ) => importTranscribedAudiobook(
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
              ),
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

  /// 导入执行器的 `transcribeAudiobook` 端口：素材库 → 转录队列 → 挡下。
  Future<DiscoveryImportOutcome> _transcribeDiscoveryAudiobook(
    TranscribeAudiobookPlan plan,
  ) {
    final SrtBookRepository srtBookRepo = SrtBookRepository(database);
    return routeTranscribeAudiobookPlan(
      plan,
      asrSupported: isAsrSupported,
      autoTranscribe: prefsRepo.audiobookAutoTranscribe,
      transcribeWithoutContent: prefsRepo.audiobookAutoTranscribeWithoutText,
      contentAlreadyInLibrary: (String contentPath) =>
          isDuplicateDiscoveryAudiobookContent(database, contentPath),
      matchMaterials: (List<String> audioPaths, String title) =>
          matchAudiobookMaterialsForAudio(
            audiobookMaterialService,
            audioPaths,
            title,
          ),
      importNow: (DiscoveryImportPlan matched) => switch (matched) {
        AlignAudiobookPlan() => importDiscoveryAudiobook(
          db: database,
          srtBookRepo: srtBookRepo,
          audiobookRepo: AudiobookRepository(database),
          plan: matched,
        ),
        SubtitleAudiobookPlan() => importDiscoverySubtitleAudiobook(
          db: database,
          srtBookRepo: srtBookRepo,
          plan: matched,
        ),
        _ => throw ArgumentError.value(matched, 'matched'),
      },
      enqueue:
          ({
            required List<String> audioPaths,
            String? contentPath,
            required String title,
          }) => audiobookTranscribeImportQueue.enqueue(
            audioPaths: audioPaths,
            contentPath: contentPath,
            title: title,
          ),
    );
  }

  Future<void> _onDownloadOnlyCompleted(
    DiscoveryMediaKind kind,
    List<String> paths,
  ) async {
    if (kind != DiscoveryMediaKind.audiobook) return;
    try {
      await discoveryImportExecutor.importPaths(kind, paths);
    } on DiscoveryImportBlockedException catch (blocked) {
      // 预期结果而非故障：不自动转录（开关关 / 无 ASR）且素材库也配不到字幕。
      // 任务已正常完成，面板对这类任务给「配对」入口，与改前一致。
      debugPrint(
        '[audiobook-auto] download-only job left for pairing: '
        '${blocked.blocker.name}',
      );
    }
  }

  /// 有声书素材库（懒建）。目录由用户在设置里指定，扫描结果缓存在服务内；
  /// 改目录后调 [AudiobookMaterialService.refresh] 重扫。
  AudiobookMaterialService get audiobookMaterialService =>
      _audiobookMaterialService ??= AudiobookMaterialService(
        readDirs: () =>
            decodeAudiobookMaterialDirs(prefsRepo.audiobookMaterialDirs),
      );
  AudiobookMaterialService? _audiobookMaterialService;

  /// 发现页源注册表（懒建，app 生命周期常驻）。内置源在此登记；加源 = 加一个
  /// adapter 实例。Sukebei（18+）默认不进「全部源」聚合，见
  /// [discoveryDisabledSourceIds]。
  ///
  /// **偏好未就绪时也必须能建**：发现页与「发现来源」设置区在初始化早期就可能
  /// 被构建（`_prefsRepo` 此时还是 null，[isPreferencesReady] 的存在本身就是
  /// 这条时序的证据），无条件解引用 [prefsRepo] 会把「早一帧打开发现页」变成
  /// 崩溃路径。此刻先给一份**不含用户自配 OPDS 源**的注册表，并记下这份是偏好
  /// 缺席时建的；等偏好就绪后第一次取用时自动重建，免得把「我配的服务器全都
  /// 不见了」latch 到整个进程生命周期。
  MediaDiscoveryService get mediaDiscoveryService {
    // 偏好就绪前建的那份不含用户自配源：偏好就绪后的第一次读取重建。
    if (_discoveryRegistryLacksPrefs && isPreferencesReady) {
      unawaited(_mediaDiscoveryServiceSlot.release());
    }
    return _mediaDiscoveryServiceSlot.obtain(
      _ownerScope,
      _buildMediaDiscoveryService,
    );
  }

  MediaDiscoveryService _buildMediaDiscoveryService() {
    _discoveryRegistryLacksPrefs = !isPreferencesReady;
    // 两道判据分开登记（判据本身只写在 store_compliance.dart）：
    //  * 内置 / 预置源与用户添加的 BT 站（种子索引，落地只有 torrent）过
    //    [StoreRestrictedCapability.externalDiscovery]——iOS 上一个都不登记；
    //  * 用户自己填地址的服务器（OPDS / AList 站点 / Audiobookshelf）过
    //    [userConfiguredServersAvailable]——iOS 也登记（2026-10-27 用户拍板：
    //    App Store 5.2.3 限制的是未授权第三方来源，连接用户自己的服务器不在此列）。
    //
    // iOS 上没有用户服务器时注册表就是空的，而不是返回 null：设置页的「发现来源」
    // 开关区、停用清单、发现页自身都无条件解引用本 getter，把合规边界做成一条
    // 空指针路径只会换来一批 iOS 专属崩溃。空注册表让这些消费端自然渲染成「没有源」。
    final bool builtInSources =
        StoreRestrictedCapability.externalDiscovery.isAvailable;
    final bool userServerSources =
        userConfiguredServersAvailable && isPreferencesReady;
    return MediaDiscoveryService(
      sources: <MediaDiscoverySource>[
        if (builtInSources) ..._builtInDiscoverySources(),
        if (userServerSources) ..._userServerDiscoverySources(),
      ],
    );
  }

  /// 内置 / 预置发现源与用户添加的 BT 站（iOS 不登记，见 [mediaDiscoveryService]）。
  List<MediaDiscoverySource> _builtInDiscoverySources() =>
      <MediaDiscoverySource>[
        CoreAudioDiscoverySource(httpClientFactory: createDownloadHttpClient),
        // 用户添加的 BT 站：Nyaa 式站点按各自生效的发现域展开成发现源（一条
        // 配置 = 一个源实例，停用的不登记，同 OPDS / AList 自配源）。没有内置站。
        if (isPreferencesReady)
          ...nyaaDiscoverySourcesForBtSites(
            prefsRepo.btSites,
            // 每次请求按当前偏好取：源实例常驻，偏好可随时改。
            qualityFilter: () => NyaaQualityFilter.fromIndex(
              isPreferencesReady ? prefsRepo.discoveryNyaaQualityFilter : 0,
            ),
          ),
        AListDiscoverySource(
          id: 'alist-erogame',
          displayName: 'erogame.space',
          priority: 20,
          baseUrl: 'https://alist.erogame.space',
          kinds: const <DiscoveryMediaKind>{DiscoveryMediaKind.game},
        ),
        ShinnkuDiscoverySource(),
      ];

  /// 用户自己填地址的服务器展开成的发现源（iOS 也登记，见 [mediaDiscoveryService]）。
  /// 只在偏好就绪后调用。
  List<MediaDiscoverySource> _userServerDiscoverySources() =>
      <MediaDiscoverySource>[
        // 用户自配的 OPDS 服务器：**运行期**由偏好展开，一条配置 = 一个源
        // 实例。停用的条目直接不进注册表（而不是进了再靠停用清单挡）——
        // 源开关列表遍历的就是本注册表，两套「关掉」的语义并存只会让设置页
        // 出现一个既在清单里又被排除的幽灵条目。
        for (final OpdsServerConfig server in prefsRepo.discoveryOpdsServers)
          if (server.enabled)
            OpdsDiscoverySource(
              config: server,
              // 用户填的是服务端根 / 网页地址、探测打通了真正的目录端点时
              // 写回（BUG-3525）。只落偏好不重建注册表：本实例已在内存里记住
              // 打通的地址，重建只会打断正在进行的浏览。
              onCatalogUrlResolved: (Uri resolved) =>
                  unawaited(persistOpdsCatalogUrl(server.id, resolved)),
            ),
        // 用户自配的 AList / OpenList 站点：同上，一条配置 = 一个源实例。
        for (final AListSiteConfig site in prefsRepo.discoveryAListSites)
          if (site.enabled) AListDiscoverySource.fromConfig(site),
        // 用户自配的 Audiobookshelf 服务器：同上。未登录的不登记——那样的源每次
        // 浏览都必然以「未登录」失败，挂在来源下拉里只是一个必红的徽标。
        for (final AudiobookshelfServerConfig server
            in prefsRepo.discoveryAudiobookshelfServers)
          if (server.enabled && server.isSignedIn)
            AudiobookshelfDiscoverySource(
              config: server,
              // 共享实例：与书库里的 ABS 标签页、流式播放共用同一份轮换中的令牌。
              sharedApi: audiobookshelfApis.apiFor(server),
            ),
      ];

  /// 注册表的源按这一代的偏好装配，自己还有 HTTP client：本代关闭或配置变更重建时
  /// close 并清槽（不 close 的话每改一次配置就漏一个 client）。它不握连接，库还没开
  /// （偏好未就绪）时也要能建，见 [_ownerScope]。
  late final OwnedSlot<MediaDiscoveryService> _mediaDiscoveryServiceSlot =
      OwnedSlot<MediaDiscoveryService>(
        'mediaDiscoveryService',
        (MediaDiscoveryService service) => service.close(),
      );

  /// 上一份注册表是否在偏好就绪前建的（因而必然缺用户自配的 OPDS 源）。
  /// 偏好就绪后第一次取用就据此重建一次，见 [mediaDiscoveryService]。
  bool _discoveryRegistryLacksPrefs = false;

  /// 重建发现源注册表：用户增删改 OPDS 服务器后必须调。
  ///
  /// 注册表是**构造期快照**（懒建后 app 生命周期常驻），不重建的话新加的服务器
  /// 要等下次冷启动才出现——与视频域资源 provider 同一个坑（[setBtSites] 改完必须
  /// 重建下载流水线运行时）。
  ///
  /// 旧实例先 close 再丢弃，否则每改一次配置就漏一个 HTTP client。
  Future<void> reloadDiscoverySources() async {
    await _mediaDiscoveryServiceSlot.release();
    notifyListeners();
  }

  /// 增删改一台 OPDS 服务器后的统一写回口：落偏好 → 重建注册表。
  ///
  /// 只经这一个入口，免得每个调用点各写一遍「写完别忘了重建」——忘了的那次
  /// 表现为「我明明保存了，发现页里却没有」。
  Future<void> setDiscoveryOpdsServers(
    Iterable<OpdsServerConfig> servers,
  ) async {
    await prefsRepo.setDiscoveryOpdsServers(servers);
    await reloadDiscoverySources();
  }

  /// 增删改一个 AList / OpenList 站点后的统一写回口（同 [setDiscoveryOpdsServers]）。
  Future<void> setDiscoveryAListSites(Iterable<AListSiteConfig> sites) async {
    await prefsRepo.setDiscoveryAListSites(sites);
    await reloadDiscoverySources();
  }

  /// 增删改 Audiobookshelf 服务器后的统一写回口（同 [setDiscoveryOpdsServers]）。
  Future<void> setDiscoveryAudiobookshelfServers(
    Iterable<AudiobookshelfServerConfig> servers,
  ) async {
    await prefsRepo.setDiscoveryAudiobookshelfServers(servers);
    audiobookshelfApis.retainOnly(prefsRepo.discoveryAudiobookshelfServers);
    await reloadDiscoverySources();
  }

  /// OPDS 地址探测（BUG-3525）打通了另一条目录地址时的写回：只改那一台服务器
  /// 的 `catalogUrl` 并落偏好；不重建注册表（同 [persistAudiobookshelfTokens]
  /// 的取舍——调用方就是正在跑请求的源实例，它已在内存里记住了打通的地址）。
  Future<void> persistOpdsCatalogUrl(String configId, Uri catalogUrl) =>
      prefsRepo.setDiscoveryOpdsServers(<OpdsServerConfig>[
        for (final OpdsServerConfig server in prefsRepo.discoveryOpdsServers)
          server.id == configId
              ? server.copyWith(catalogUrl: catalogUrl)
              : server,
      ]);

  /// 每台 Audiobookshelf 服务器一个共享协议层实例（令牌轮换不能被多个实例踩）。
  /// 其它地方要访问 ABS 一律经它借，见 [AudiobookshelfApiRegistry]。
  AudiobookshelfApiRegistry get audiobookshelfApis =>
      _audiobookshelfApisSlot.obtain(
        _processLifetime,
        () => AudiobookshelfApiRegistry(
          persistTokens: persistAudiobookshelfTokens,
        ),
      );
  late final OwnedSlot<AudiobookshelfApiRegistry> _audiobookshelfApisSlot =
      OwnedSlot<AudiobookshelfApiRegistry>(
        'audiobookshelfApis',
        (AudiobookshelfApiRegistry registry) => registry.close(),
      );

  /// 字幕书的远端音频绑定 → 可播放的流式接缝；服务器配置已删 / 已登出 / 不是
  /// Audiobookshelf 时返回 null（调用方当作「没有可播放的音频」）。
  AudiobookRemotePlayback? remotePlaybackFor(RemoteAudioBinding binding) {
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
        return audiobookshelfApis.apiFor(server);
      }
    }
    return null;
  }

  /// 起会话用的解析器：本机书照旧，绑在服务器上的字幕书走流式。
  AudiobookSessionLauncher newAudiobookSessionLauncher() =>
      AudiobookSessionLauncher(database, remoteResolver: remotePlaybackFor);

  /// 协议层刷新令牌后的持久化：refresh token 每次刷新都轮换，不写回的话下次冷
  /// 启动拿的是已作废的旧值，宽限期一过就只能重新登录。
  ///
  /// 只落偏好、**不**重建注册表：调用方就是注册表里正在跑请求的那个源实例，
  /// 重建会把它 close 掉。它手上已经是新令牌，不需要重建来「生效」。
  Future<void> persistAudiobookshelfTokens(
    String configId,
    AudiobookshelfTokens tokens,
  ) => prefsRepo.setDiscoveryAudiobookshelfServers(
    replaceAudiobookshelfTokens(
      prefsRepo.discoveryAudiobookshelfServers,
      configId,
      tokens,
    ),
  );

  /// 「全部源」聚合排除的源 id（用户显式单选某源时不受限）。
  Set<String> get discoveryDisabledSourceIds => <String>{
    for (final String id in prefsRepo.discoveryDisabledSources.split(','))
      if (id.trim().isNotEmpty) id.trim(),
  };

  /// 旧内置 BT 站的一次性升级迁移（判据与规则见引擎 `bt_site_legacy_migration.dart`）。
  ///
  /// 老用户信号：首页首帧写的 `first_time_setup` / 新手引导写的 `onboarding_completed`
  /// 已落过盘（与 [PreferencesRepository.settleSrsMiningTargetInstallDefault] 同一判据；
  /// 本方法先于首页跑，全新安装此时两者都不存在），或旧内置源的启停偏好、订阅 / 任务
  /// 上引用旧内置 provider id 的数据。iOS 上旧版从没有发现源 / 下载中心，对应的站点不迁。
  Future<void> _settleLegacyBuiltinBtSites() async {
    bool stored(String key) =>
        prefsRepo.getPref(key, defaultValue: null) != null;
    try {
      await runLegacyBuiltinBtSitesMigration(
        prefsRepo,
        existingInstall:
            stored('first_time_setup') || stored('onboarding_completed'),
        usage: await scanLegacyBtSourceUsage(_database),
        hostHadDiscoverySources:
            StoreRestrictedCapability.externalDiscovery.isAvailable,
        hostHadResourceSearch: StoreRestrictedCapability.downloads.isAvailable,
        onDecodeError: (Object error, StackTrace stack) => ErrorLogService
            .instance
            .log('AppModel.settleLegacyBuiltinBtSites.decode', error, stack),
      );
    } on Object catch (error, stack) {
      // 迁移失败不能拖垮启动；标记没写，下次启动重试。
      ErrorLogService.instance.log(
        'AppModel.settleLegacyBuiltinBtSites',
        error,
        stack,
      );
    }
  }

  /// 用户添加的 BT 站（偏好未就绪时为空）。
  List<BtSiteConfig> get btSites =>
      isPreferencesReady ? prefsRepo.btSites : const <BtSiteConfig>[];

  /// 增删改 / 启停 / 重新检测 BT 站后的统一写回口：落偏好 → 重建下载流水线
  /// 运行时（资源 provider 是构造期快照）→ 重建发现源注册表 → 唤醒因「没有
  /// 可用 BT 站」暂停的订阅（新站点下一次检查立刻接上，不等节流间隔）。
  Future<void> setBtSites(Iterable<BtSiteConfig> sites) async {
    await prefsRepo.setBtSites(sites);
    await reloadVideoDownloadPipelineRuntime();
    await reloadDiscoverySources();
    final VideoDownloadSubscriptionService? subscriptions =
        _videoDownloadSubscriptionService;
    if (subscriptions != null) {
      unawaited(
        subscriptions.wakeBtSiteMissingSubscriptions().catchError(
          (Object error, StackTrace stack) => ErrorLogService.instance.log(
            'AppModel.setBtSites.wake',
            error,
            stack,
          ),
        ),
      );
    }
    // 旧番剧订阅（JSON 存储、走 Nyaa 式站点）同样会因缺站停在「没有可用的 BT 站」。
    final AnimeDownloadSubscriptionService? animeSubscriptions =
        _animeDownloadSubscriptionService;
    if (animeSubscriptions != null) {
      unawaited(
        animeSubscriptions.wakeBtSiteMissingSubscriptions().catchError(
          (Object error, StackTrace stack) => ErrorLogService.instance.log(
            'AppModel.setBtSites.wakeAnime',
            error,
            stack,
          ),
        ),
      );
    }
    notifyListeners();
  }

  /// 自动识别一个 BT 站地址是哪种站点（添加 / 重新检测）。失败抛
  /// [BtSiteProbeException]，界面只显示中性提示。给了 [parser]（用户导入的解析
  /// 规则）就不自动识别，改为按规则验证，[cookie] 随请求发给站点。
  Future<BtSiteProbeResult> detectBtSite(
    String url, {
    bool allowInsecureHttp = false,
    BtSiteParserRule? parser,
    String cookie = '',
  }) async {
    final http.Client client = await createDownloadHttpClient();
    try {
      return await probeBtSite(
        url,
        client: client,
        allowInsecureHttp: allowInsecureHttp,
        parser: parser,
        cookie: cookie,
      );
    } finally {
      client.close();
    }
  }

  /// 设置页「测试搜索」：用 [query] 在 [site] 上搜一次它生效的第一个视频域，返回
  /// 条数；失败抛 [ExternalProviderFailure]（或底层异常）。站点没有生效的视频域
  /// 时返回 null（只用于发现页的站点没有资源搜索可测）。
  Future<int?> testBtSiteSearch(
    BtSiteConfig site, {
    String query = 'test',
  }) async {
    final http.Client client = await createDownloadHttpClient();
    final VideoResourceProvider? provider = createBtSiteResourceProvider(
      site.copyWith(enabled: true),
      client,
    );
    if (provider == null) {
      // 没有 provider 接手 client，就没人会关它。
      client.close();
      return null;
    }
    try {
      final VideoDiscoveryCategory category = provider.categories.first;
      final ProviderBatchResult<VideoResourceCandidate> result = await provider
          .search(
            VideoResourceSearchRequest(
              query: query,
              media: VideoMediaReference(
                providerId: 'bt-site-test',
                mediaId: 'bt-site-test',
                mediaKind: category == VideoDiscoveryCategory.movie
                    ? VideoMetadataMediaKind.movie
                    : VideoMetadataMediaKind.tv,
                discoveryCategory: category,
                title: query,
              ),
              limit: 100,
            ),
          );
      if (result.isTotalFailure) throw result.failures.first;
      return result.items.length;
    } finally {
      provider.close();
    }
  }

  /// 开/关一个发现源。停用清单是逗号分隔的字符串，读写都只经这一个入口，
  /// 免得每个调用点各写一份 split/join。
  Future<void> setDiscoverySourceEnabled(String sourceId, bool enabled) async {
    await prefsRepo.setDiscoveryDisabledSources(
      _toggleDisabledId(discoveryDisabledSourceIds, sourceId, enabled),
    );
    notifyListeners();
  }

  static String _toggleDisabledId(
    Set<String> current,
    String sourceId,
    bool enabled,
  ) {
    final Set<String> next = <String>{...current};
    if (enabled) {
      next.remove(sourceId);
    } else {
      next.add(sourceId);
    }
    final List<String> sorted = next.toList()..sort();
    return sorted.join(',');
  }

  /// 发现页直链下载队列（懒建，app 生命周期常驻——关闭发现页不中断下载，
  /// 语义同 [mangaDownloadService]）。
  DiscoveryDownloadQueue get discoveryDownloadQueue {
    final ResourceScope scope = _ownerScope;
    final DiscoveryDownloadQueue queue = _discoveryDownloadQueueSlot.obtain(
      scope,
      _buildDiscoveryDownloadQueue,
    );
    // BUG-2714：队列有未结束任务时挂下载保活（后登记先收：保活先于队列撤）。
    _discoveryDownloadKeepAliveSlot.obtain(
      scope,
      () => DiscoveryDownloadKeepAliveBinding(queue),
    );
    return queue;
  }

  DiscoveryDownloadQueue _buildDiscoveryDownloadQueue() =>
      DiscoveryDownloadQueue(
        resolvePayload: (DiscoveryResourceItem item) {
          // 直链条目（控制通道 `dl add <url>`）没有发现源，payload 入队时已物化。
          final DiscoveryHttpPayload? direct = directLinkPayloadOf(item);
          if (direct != null) return Future<DiscoveryPayload>.value(direct);
          final MediaDiscoverySource? source = mediaDiscoveryService.sourceById(
            item.sourceId,
          );
          if (source == null) {
            throw StateError('unknown discovery source: ${item.sourceId}');
          }
          return source.resolvePayload(item);
        },
        importer: (DiscoveryDownloadTask task, File file) =>
            discoveryImportExecutor.importDownload(task, file),
        // BUG-4354：下载网关回人机验证挑战时弹 WebView 解题（UI 装好解题器前为 null）。
        challengeSolver: DownloadGatewayChallengeGate.solve,
      );

  late final OwnedSlot<DiscoveryDownloadQueue> _discoveryDownloadQueueSlot =
      OwnedSlot<DiscoveryDownloadQueue>(
        'discoveryDownloadQueue',
        (DiscoveryDownloadQueue queue) => queue.dispose(),
      );
  late final OwnedSlot<DiscoveryDownloadKeepAliveBinding>
  _discoveryDownloadKeepAliveSlot =
      OwnedSlot<DiscoveryDownloadKeepAliveBinding>(
        'discoveryDownloadKeepAlive',
        (DiscoveryDownloadKeepAliveBinding binding) => binding.dispose(),
      );

  /// 发现页下载的落盘目录（与 torrent 同根：用户配置的下载根 → 默认根
  /// [downloadDefaultSaveRoot]，再按媒体域分子目录）。
  ///
  /// 默认根与下载中心共用 [_resolveDownloadDefaultSaveRoot] 这一个派生点，但**不**
  /// 依赖下载中心已启动：iOS 没有下载中心却可以从用户自配服务器下载，「浏览」模块
  /// 关掉的桌面 / Android 同理；以前读的是只在下载中心启动时才赋值的字段，这些情况下
  /// 根是空串，落点退化成相对路径 `discovery/<kind>`，任务永远失败。
  Future<String> discoveryDownloadDirFor(DiscoveryMediaKind kind) async =>
      (await currentDownloadLayout()).discoveryPath(kind.name);

  /// The pipeline persists `stage=download` only after this checkpoint. This
  /// closes the one-minute periodic-save gap where an unclean app exit could
  /// leave Drift tracking a torrent that the embedded engine cannot restore.
  ///
  /// [callback] 指向发起这次投递的流水线所属的那一代。这是那一代的资源发出的回调，不是
  /// 启动流程：那一代关闭途中（流水线正在排空）也必须完整跑完——保留集合刷新、resume
  /// 落盘，然后流水线才把 `stage=download` 写进库。
  Future<void> _checkpointEmbeddedVideoDownload(
    VideoDownloadJobRow job,
    SessionCallback callback,
  ) async {
    if (job.backendKind != QbConnectionConfig.backendEmbedded) return;
    final EmbeddedResumeSnapshotSaver? save = embeddedResumeSnapshotSaver;
    if (save == null) return;
    try {
      final AnimeDownloadPlanStore? store = _animeDownloadPlanStore;
      final Set<String> keepIds = store == null
          ? await loadEmbeddedTorrentResumeIds(callback.database)
          : await _refreshAnimeDownloadPlanIdsInCallback(store, callback);
      await save(keepIds, force: true);
    } catch (e) {
      debugPrint('[torrent] post-enqueue resume checkpoint failed: $e');
    }
  }

  /// TODO-1961-a：启动时按需恢复上次的内置引擎会话。
  /// 没有可恢复的种子就**不建 session**（见 BUG-1053）。
  ///
  /// 保留集合读自 [session] 这一代的库；这一代在途中开始关闭就停下（见
  /// [DatabaseSession.whileOpen]），不拿上一代的集合去恢复 / 剪枝。
  Future<void> _restoreEmbeddedTorrentSession(
    AnimeDownloadPlanStore store,
    DatabaseSession session,
  ) async {
    final String? resumeDir = _embeddedTorrentResumeDir;
    if (resumeDir == null || !_supportsEmbeddedTorrent()) return;
    final Set<String> planIds = await session.whileOpen(
      _refreshAnimeDownloadPlanIds(store, session),
    );
    if (planIds.isEmpty) return;
    bool hasRestorable = false;
    try {
      final Directory dir = Directory(resumeDir);
      if (!await session.whileOpen(dir.exists())) return;
      final List<FileSystemEntity> entries = await session.whileOpen(
        dir.list().toList(),
      );
      for (final FileSystemEntity entity in entries) {
        if (entity is! File || !entity.path.endsWith('.resume')) continue;
        final String id = path
            .basenameWithoutExtension(entity.path)
            .toLowerCase();
        if (planIds.contains(id)) {
          hasRestorable = true;
          break;
        }
      }
    } on FileSystemException {
      return;
    }
    if (!hasRestorable) return;
    final EmbeddedTorrentHostClient? host = await session.whileOpen(
      _ensureEmbeddedTorrentHost(),
    );
    // host 已经被别处（下载服务 tick）先建出来时，那次 open 可能因为计划 id
    // 还没加载而跳过了恢复（[EmbeddedTorrentHost.hasRestored] = false）。
    // 真相源到位了就在这里补做一次，别让「本次启动不续传」变成常态。
    if (host != null && !host.hasRestored) {
      await session.whileOpen(host.restoreFromResume(planIds));
      // 这个防御性延迟恢复发生在 host 已应用用户配置之后；恢复出的活跃下载
      // 需要立即重开 discovery，不能等下一次维护 tick。
      await session.whileOpen(host.reconcileNetworkDiscoveryState());
    }
  }

  /// TODO-1961-a：周期性把 resume data 落盘（host 内部按
  /// [EmbeddedTorrentHost.resumeSaveInterval] 节流，这里每 tick 调是安全的）。
  /// [callback] 指向发起这一 tick 的下载服务所属的那一代（资源回调：那一代关闭途中在飞
  /// 的这一 tick 照常存完）。
  Future<void> _saveEmbeddedTorrentResume(SessionCallback callback) async {
    final EmbeddedResumeSnapshotSaver? save = embeddedResumeSnapshotSaver;
    final AnimeDownloadPlanStore? store = _animeDownloadPlanStore;
    if (save == null || store == null) return;
    try {
      final Set<String> keepIds = await _refreshAnimeDownloadPlanIdsInCallback(
        store,
        callback,
      );
      await save(keepIds);
    } catch (e) {
      // 保存失败不打断下载轮询（下轮再试），但必须留痕：resume 长期写不进去
      // 等于「重启后所有下载蒸发」，静默吞掉用户和开发者都看不见。
      debugPrint('[torrent] resume snapshot tick failed: $e');
    }
  }

  /// 下载完成的书籍（epub）入库回调：逐个走 [EpubImporter] 进阅读库
  /// （DuplicatePolicy.skip()，重复导入不报错），返回成功入库的书本数。单本失败跳过。
  Future<int?> _importDownloadedBooks(
    AnimeDownloadPlan plan,
    List<String> bookAbsolutePaths,
  ) async {
    int imported = 0;
    for (final String filePath in bookAbsolutePaths) {
      try {
        await EpubImporter.importFromPath(
          db: database,
          filePath: filePath,
          fileName: path.basename(filePath),
          policy: const DuplicatePolicy.skip(),
        );
        imported++;
      } on DatabaseWorkCancelledException {
        // 换库 / 关库中断（BUG-5387 审查遗留）不是单本失败：整批停下，计划留待重放。
        rethrow;
      } catch (_) {
        // 单本导入失败跳过，不影响其它书与计划状态（有成功即算入库）。
      }
    }
    return imported;
  }

  /// 本次安装的内置引擎运行库能否加载（本平台支持 + DLL 能加载）。**只看运行库**，
  /// 与下载服务起没起无关——下载后端引导的「缺少运行库」只能据此判断。
  ///
  /// 反馈 cliIUL82nf：以前只有 [isEmbeddedTorrentReady] 一个判据，它把「DLL 能否
  /// 加载」与「下载服务已备好落盘路径」用 `&&` 合在一起，服务没起时短路、根本不
  /// 探测 DLL，引导就把「服务未启动」误报成「本次安装缺少内置引擎运行库」。
  ///
  /// BUG-1053：这是**能力探测**，不代表已经开了 session。探测只加载 DLL、不碰网络，
  /// 真会话由 [_ensureEmbeddedTorrentHost] 在要下载时才建。
  bool get isEmbeddedTorrentRuntimeAvailable =>
      _embeddedTorrentHost != null ||
      (supportsEmbeddedTorrent && probeEmbeddedTorrentRuntime());

  /// DLL 探测本体（只加载引擎、不建 session、结果由宿主缓存）。单独成方法只为
  /// 让测试在没有原生库的环境里替换掉它。
  @protected
  bool probeEmbeddedTorrentRuntime() => EmbeddedTorrentHost.probeAvailable();

  /// 下载服务是否已为内置引擎备好落盘路径（下载根 + resume 目录），且本进程没有
  /// 为数据根迁移把引擎释放掉。与 [_embeddedTorrentHostCapabilities] 同一判据：
  /// 这一位为假时懒建入口必然交不出内置后端。
  bool get isEmbeddedTorrentHostPrepared =>
      !_embeddedTorrentReleasedForDataRootMove &&
      _embeddedTorrentSaveRoots != null &&
      _embeddedTorrentResumeDir != null;

  /// 内置引擎此刻能不能接任务：运行库可用 **且** 下载服务已备好路径（或 session
  /// 已经开着）。新任务的后端选择、上传同意弹窗、后端身份都看这一位；要回答
  /// 「运行库在不在」用 [isEmbeddedTorrentRuntimeAvailable]。
  bool get isEmbeddedTorrentReady =>
      _embeddedTorrentHost != null ||
      (isEmbeddedTorrentHostPrepared && isEmbeddedTorrentRuntimeAvailable);

  /// 按配置解析出应使用的下载后端（供下载对话框的推送按钮与轮询服务共用
  /// 同一选择逻辑）。调用方用完须 `close()`（内置引擎的视图 close 是 no-op，
  /// 不连累常驻 session）。
  TorrentBackend createTorrentBackend(QbConnectionConfig config) =>
      _torrentBackendFor(config);

  /// 内置引擎后端代理（同步交出，方法里再等宿主就绪）。宿主建不出来 → null。
  ///
  /// BUG-1053：到这里才是「真的要用下载后端」，session 在此懒建（幂等）。
  /// BUG-3577：懒建是起工作 isolate，异步；能不能建由 DLL 探测同步判定。
  TorrentBackend? _embeddedTorrentBackendProxy(QbConnectionConfig config) {
    final EmbeddedTorrentHostCapabilities? capabilities =
        _embeddedTorrentHostCapabilities();
    if (capabilities == null) return null;
    return EmbeddedTorrentBackendProxy(
      host: _ensureEmbeddedTorrentHost(),
      capabilities: capabilities,
      trackerSubscriptionService: _trackers,
      autoAddTrackerSubscription: config.autoAddTrackerSubscription,
      trackerSubscriptionUrl: config.trackerSubscriptionUrl,
    );
  }

  /// 「下载后端 = 互联设备」：借那台已配对 host 的 BT 引擎。没选定设备 → null。
  TorrentBackend? _remoteFushiTorrentBackend(QbConnectionConfig config) {
    if (!config.isConfigured) return null;
    return RemoteFushiTorrentBackend(
      repo: SyncRepository(database),
      host: InterconnectHostRef.persisted(
        hostId: config.remoteHostId,
        anchorUrl: config.remoteHostUrl,
      ),
      trackerSubscriptionService: _trackers,
      autoAddTrackerSubscription: config.autoAddTrackerSubscription,
      trackerSubscriptionUrl: config.trackerSubscriptionUrl,
    );
  }

  /// 后端选择：配置选内置且宿主可用 → 内置引擎的共享 session 视图；否则
  /// 外接 qBittorrent（默认 / 内置不可用时的回退）。
  TorrentBackend _torrentBackendFor(QbConnectionConfig config) {
    final String backend = config.resolveBackend(
      embeddedSupported: _supportsEmbeddedTorrent(),
    );
    if (backend == QbConnectionConfig.backendEmbedded) {
      final TorrentBackend? embedded = _embeddedTorrentBackendProxy(config);
      if (embedded != null) return embedded;
    }
    if (backend == QbConnectionConfig.backendFushiHost) {
      final TorrentBackend? remote = _remoteFushiTorrentBackend(config);
      if (remote != null) return remote;
    }
    return QbTorrentBackend(
      QBittorrentClient(
        baseUrl: config.baseUrl,
        username: config.username,
        password: config.password,
      ),
      trackerSubscriptionService: _trackers,
      autoAddTrackerSubscription: config.autoAddTrackerSubscription,
      trackerSubscriptionUrl: config.trackerSubscriptionUrl,
    );
  }

  /// 本平台是否具备内置 libtorrent 引擎。UI（后端选择器 / 配置引导）与运行时
  /// 后端解析共用同一判据，别再各处手抄一份 `Platform.isXxx` 串。
  bool get supportsEmbeddedTorrent => _supportsEmbeddedTorrent();

  /// 内置 libtorrent 支持的平台：桌面 + Android（`libfushi_torrent_ffi.so`
  /// 经 jniLibs 随包）。iOS 不支持：从不构建也从不打包内置引擎产物。
  bool _supportsEmbeddedTorrent() =>
      hostPlatform.isDesktop || hostPlatform.isAndroid;

  /// 每系列记住的 Jimaku 字幕语言偏好（TODO-674）。
  Map<String, String> get jimakuPreferredLanguages =>
      prefsRepo.jimakuPreferredLanguages;

  Future<void> setJimakuPreferredLanguage(String seriesKey, String langCode) =>
      prefsRepo.setJimakuPreferredLanguage(seriesKey, langCode);

  /// 远端/流媒体视频用户手选的字幕来源持久化（退出重进恢复；根因见
  /// [PreferencesRepository.remoteSubtitleSources]）。
  String? remoteSubtitleSource(String bookUid, {int episodeIndex = 0}) =>
      prefsRepo.remoteSubtitleSource(bookUid, episodeIndex: episodeIndex);

  Future<void> setRemoteSubtitleSource(
    String bookUid,
    int episodeIndex,
    String? source,
  ) => prefsRepo.setRemoteSubtitleSource(bookUid, episodeIndex, source);

  // 注：远端视频播放偏好（调轴/音轨/副字幕源/副字幕调轴）不再走本层门面——统一
  // 落 `video_remote_*_` prefs 键对（播放偏好同步泛化批，键定义在
  // fushi_library_host_service.dart，页面直用 prefsRepo.getPref/setPref）。

  bool get reverseNavigationBar => prefsRepo.reverseNavigationBar;

  /// MD3 悬浮底栏图标下是否显示标签（设置 · 外观，默认显示）。
  bool get navBarLabelsVisible => prefsRepo.navBarLabelsVisible;
  Future<void> setNavBarLabelsVisible(bool value) =>
      prefsRepo.setNavBarLabelsVisible(value);
  AdaptiveNavBarStyle get navBarStyle => prefsRepo.navBarStyle;
  Future<void> setNavBarStyle(AdaptiveNavBarStyle value) =>
      prefsRepo.setNavBarStyle(value);
  void toggleReverseNavigationBar() => prefsRepo.toggleReverseNavigationBar();

  bool get reverseReaderBottomBar => prefsRepo.reverseReaderBottomBar;
  void toggleReverseReaderBottomBar() =>
      prefsRepo.toggleReverseReaderBottomBar();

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

  // ── dictionary import (delegated to DictionaryImportManager) ────────

  Future<void> importDictionaryFromDirectory({
    required Directory directory,
    required ValueNotifier<String> progressNotifier,
    required ValueNotifier<int?> countNotifier,
    required ValueNotifier<int?> totalNotifier,
    required Function() onImportSuccess,
    VoidCallback? onMemoryError,
  }) => _dictImportManager.importFromDirectory(
    directory: directory,
    progressNotifier: progressNotifier,
    countNotifier: countNotifier,
    totalNotifier: totalNotifier,
    onImportSuccess: onImportSuccess,
    lowMemoryMode: lowMemoryMode,
    onMemoryError: onMemoryError,
  );

  Future<void> importDictionary({
    required File file,
    required ValueNotifier<String> progressNotifier,
    required Function() onImportSuccess,
    List<File> cssFiles = const [],
    List<Directory> fontDirs = const [],
    VoidCallback? onMemoryError,
    // TODO-609：在线更新走 force=true（同名直接重导）+ sourceOverride（catalog 的
    // 下载/index URL 回填来源）。默认 null/false，本地导入向后兼容、行为不变。
    bool forceReplaceExisting = false,
    Map<String, String>? sourceOverride,
    // BUG-1595：更新入口传入被点击的词典作显式替换目标——新包标题变化（如标题
    // 携带版本号）时仍替换该目标而非按 title 误判成新增。普通导入不传，行为不变。
    Dictionary? replaceTarget,
  }) async {
    try {
      await _dictImportManager.importFromFile(
        file: file,
        progressNotifier: progressNotifier,
        onImportSuccess: onImportSuccess,
        lowMemoryMode: lowMemoryMode,
        cssFiles: cssFiles,
        fontDirs: fontDirs,
        onMemoryError: onMemoryError,
        forceReplaceExisting: forceReplaceExisting,
        sourceOverride: sourceOverride,
        replaceTarget: replaceTarget,
      );
    } finally {
      // BUG-1492：词典集合变了，已经渲染在屏上的查词结果还停在旧集合上。缓存失效由
      // dictRepo 的写/删路径负责，这里只负责把「重查一次」推给已打开的查词页/弹窗，
      // 与 delete / reorder 路径对称（BUG-355）。放 finally：覆盖导入失败时旧词典可能
      // 已被删掉，那种半状态同样必须让 UI 重查，不能停在更旧的结果上。
      dictionarySearchAgainNotifier.notifyListeners();
    }
  }

  // ── dictionary auto-update (TODO-861③, ported from Hoshi 94d0c41) ────

  bool get autoUpdateDictionaries => prefsRepo.autoUpdateDictionaries;
  Future<void> setAutoUpdateDictionaries(bool value) =>
      prefsRepo.setAutoUpdateDictionaries(value);

  DictionaryUpdateInterval get dictionaryUpdateInterval =>
      DictionaryUpdateInterval.fromName(prefsRepo.dictionaryUpdateIntervalName);
  Future<void> setDictionaryUpdateInterval(DictionaryUpdateInterval interval) =>
      prefsRepo.setDictionaryUpdateIntervalName(interval.name);

  DateTime? get lastDictionaryUpdateAt => prefsRepo.lastDictionaryUpdateAt;

  /// TODO-861③：启动时 check-due 自动更新词典（前台、静默、不弹错）。先用纯函数
  /// [shouldAutoUpdateDictionaries] 守门（未开 / 未到期 / 无可更新 / 正忙 → 直接
  /// 返回），再逐本拉远端 index 比 revision、有新版才下载 force 重导。**失败不中断
  /// 整批**（逐本 try/catch 收集失败）；整批检查完成（无新版也算完成）才写
  /// `lastDictionaryUpdateAt`，任一本检查/重导失败则不推进时间，留待下次启动重试。
  /// 复用手动更新同款「下载→force 重导（保留 order/hidden/collapsed）」链路。
  ///
  /// BUG-1500：整批跑在 [dictionaryDownloadController] 的互斥 `run` 里。此前的再入
  /// 守卫是本类私有的 `_autoUpdateInProgress`，而手动下载用的是词典页私有的
  /// `_isDownloading`——两个 bool 互不感知，用户在词典页点「更新」的同时启动 hook 正
  /// 在静默更新同一本词典时，两条流程会同时使用**同一个** `<资源目录>/import_temp`
  /// 暂存目录，后者的 `deleteSync(recursive: true)` 直接把前者正在写的暂存删掉；更糟
  /// 的是两边都会「删旧目录 + 删 meta 再 publish」，交错执行能落成「旧的已删、新的没
  /// 落地」。收进同一把锁后，谁先谁独占，另一条直接跳过（自动更新本就是 check-due，
  /// 跳过一轮下次启动重来，零损失）。
  Future<void> maybeAutoUpdateDictionaries() async {
    if (!autoUpdateDictionaries) return;
    final List<Dictionary> updatable = dictionaries
        .where((Dictionary d) => d.isUpdatable)
        .toList();
    if (!shouldAutoUpdateDictionaries(
      now: DateTime.now(),
      lastUpdate: lastDictionaryUpdateAt,
      interval: dictionaryUpdateInterval,
      hasUpdatable: updatable.isNotEmpty,
      isBusy: dictionaryDownloadController.isBusy,
    )) {
      return;
    }
    await dictionaryDownloadController.run(
      initialMessage: t.dict_update_checking,
      body: (DictionaryDownloadJob job) async {
        int completedCount = 0;
        for (final Dictionary dictionary in updatable) {
          // 用户在状态行/进度框里按了取消 → 本间边界停整批（当前这本已完整发布）。
          if (job.isCancelled) break;
          try {
            job.markDownloadPhase();
            job.message.value = t.dict_update_checking;
            final DictionaryRemoteIndexResult remote =
                await DictionaryUpdateService.fetchRemoteIndexResult(
                  dictionary.indexUrl,
                );
            if (!remote.succeeded) {
              debugPrint(
                '[Fushi] auto dict update could not check '
                '${dictionary.name}',
              );
              continue;
            }
            if (!DictionaryUpdateService.needsUpdate(
              dictionary.revision,
              remote.revision,
            )) {
              completedCount++;
              continue;
            }
            await redownloadAndReimportDictionary(dictionary, remote, job);
            completedCount++;
          } catch (e, stack) {
            if (DictionaryDownloadController.isCancellation(e)) break;
            // 单本失败不中断其余（移植 Hoshi 的 failures-collect 语义）。
            ErrorLogService.instance.log(
              'AppModel.autoUpdateDictionary',
              e,
              stack,
            );
            debugPrint(
              '[Fushi] auto dict update failed for '
              '${dictionary.name}: $e',
            );
          }
        }
        // BUG-1281：检查成功且无需更新也是完整成功；旧逻辑只在真正重导过词典时写
        // 时间，导致长期没有新版的用户永远显示“从未”并在每次启动重复联网。
        if (didCompleteDictionaryAutoUpdateBatch(
          totalCount: updatable.length,
          completedCount: completedCount,
        )) {
          await prefsRepo.setLastDictionaryUpdateAt(DateTime.now());
        }
        // 静默路径：不弹结果 toast（TODO-861③ 的原语义，失败也不打扰）。
        return null;
      },
    );
  }

  /// 静默下载 + force 重导单本词典（复用手动链路语义：保留 order/hidden/collapsed，
  /// 回填 isUpdatable/URL 来源）。进度写进 [job] 的 notifier，让「后台正在更新什么」
  /// 在词典页状态行 / 进度框里可见且可取消（下载阶段）。
  ///
  /// BUG-2707：下载地址与回写来源都取自 [remote]（远端 index 声明的新版地址），
  /// 本地记录的旧 downloadUrl 可能钉在旧版本目录，拿它下载等于重导旧包。
  ///
  /// 公开给桌面 CLI 的 `dict update`（`ctl_dictionary_routes.dart`）复用，与启动期
  /// 自动更新同一条「下载 → 显式替换目标重导」链路，不另写一套。
  Future<void> redownloadAndReimportDictionary(
    Dictionary dictionary,
    DictionaryRemoteIndexResult remote,
    DictionaryDownloadJob job,
  ) async {
    final Directory tempDir = Directory(
      path.join(dictionaryResourceDirectory.path, 'auto_update_temp'),
    );
    try {
      job.markDownloadPhase();
      job.progress.value = 0;
      job.message.value = t.dict_update_updating(name: dictionary.name);
      final Map<String, String> sourceOverride = remote.updatedSourceMetadata(
        localDownloadUrl: dictionary.downloadUrl,
        localIndexUrl: dictionary.indexUrl,
      );
      final File zipFile = await DictionaryDownloader.download(
        url: remote.resolveDownloadUrl(dictionary.downloadUrl),
        tempDir: tempDir,
        progressNotifier: job.progress,
        cancelToken: job.cancelToken,
        // BUG-3887 续：iOS 进程被回收后新进程据此接着下、按同一配方重导。
        handoffPayload: DictionaryImportRecipe.update(
          name: dictionary.effectiveDisplayName,
          replaceTargetName: dictionary.name,
          sourceOverride: sourceOverride,
          forceReplaceExisting: true,
        ).toPayload(),
      );
      job.markImportPhase();
      job.progress.value = 0;
      await importDictionary(
        file: zipFile,
        progressNotifier: job.message,
        onImportSuccess: () {},
        forceReplaceExisting: true,
        // BUG-1595：自动更新替换的就是这本——远端包哪怕改了标题（title 携带版本
        // 号等）也不允许按 title 误判成新增、旧本残留。
        replaceTarget: dictionary,
        sourceOverride: sourceOverride,
      );
    } finally {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  }

  /// BUG-3887 续：接手上一个进程留下的在途词典下载（iOS 系统后台会话；其余平台没有
  /// [dictionaryDownloadRecovery]，直接返回）。
  ///
  /// 进程是被系统回收的，传输却还在守护进程里跑（或已经下完落盘）：在这里接回来，
  /// 按随下载持久化的 [DictionaryImportRecipe] 走与原流程同一条 [importDictionary]。
  /// 导入要等 app 回到前台再跑——系统把 app 唤醒到后台只给几十秒，导入「导新 → 删旧
  /// → publish」中途被杀会把旧词典删掉。
  Future<void> resumeInterruptedDictionaryDownloads() async {
    final DictionaryDownloadRecovery? recovery = dictionaryDownloadRecovery;
    if (recovery == null) return;
    final List<AdoptedDictionaryDownload> adopted = await recovery();
    if (adopted.isEmpty) return;
    await _untilAppResumed();
    await dictionaryDownloadController.resumeAdoptedDownloads(
      adopted: adopted,
      resolve: (DictionaryDownloadHandoff handoff) =>
          resumableDictionaryImportFor(
            handoff: handoff,
            installed: dictionaries,
            importer:
                ({
                  required File file,
                  required ValueNotifier<String> progressNotifier,
                  required DictionaryImportRecipe recipe,
                  required Dictionary? replaceTarget,
                }) => importDictionary(
                  file: file,
                  progressNotifier: progressNotifier,
                  onImportSuccess: () {},
                  forceReplaceExisting: recipe.forceReplaceExisting,
                  sourceOverride: recipe.sourceOverride,
                  replaceTarget: replaceTarget,
                ),
          ),
    );
  }

  /// 等 app 处于前台（已在前台立即返回）。
  static Future<void> _untilAppResumed() {
    final AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) {
      return Future<void>.value();
    }
    final Completer<void> resumed = Completer<void>();
    late final AppLifecycleListener listener;
    listener = AppLifecycleListener(
      onResume: () {
        listener.dispose();
        if (!resumed.isCompleted) resumed.complete();
      },
    );
    return resumed.future;
  }

  /// 用户手动指定词典内容语言（BCP-47），null = 恢复自动（读 index.json 声明）。
  Future<void> setDictionaryLanguageOverride(
    Dictionary dictionary,
    String? language,
  ) => dictRepo.setDictionaryLanguageOverride(dictionary, language);

  Future<void> setDictionaryDisplayName(
    Dictionary dictionary,
    String? displayName,
  ) => dictRepo.setDictionaryDisplayName(dictionary, displayName);

  /// BUG-2158：折叠三态循环（继承 → 显式展开 → 显式折叠 → 继承）。
  /// 旧的 `toggleDictionaryCollapsed` 双态入口已删除，不与本方法并存。
  Future<void> cycleDictionaryCollapseState(Dictionary dictionary) =>
      dictRepo.cycleDictionaryCollapseState(
        dictionary,
        JapaneseLanguage.instance.languageCode,
      );

  Future<void> setDictionaryCollapseState(
    Dictionary dictionary,
    DictionaryCollapseState state,
  ) => dictRepo.setDictionaryCollapseState(
    dictionary,
    JapaneseLanguage.instance.languageCode,
    state,
  );

  Future<void> setDictionaryHidden(Dictionary dictionary, bool hidden) =>
      dictRepo.setDictionaryHidden(
        dictionary,
        JapaneseLanguage.instance.languageCode,
        hidden,
      );

  /// 开关混合词典的汉字部分（「汉字」分区里的开关），术语部分不受影响。
  Future<void> setDictionaryKanjiPartHidden(
    Dictionary dictionary,
    bool hidden,
  ) => dictRepo.setDictionaryKanjiPartHidden(dictionary, hidden);

  /// 汉字卡的折叠三态（拍板台 6uasoIUvSR，「汉字」分区里的折叠控件）：混合词典写它
  /// 汉字部分自己的键，纯 kanji 词典就是它自己的三态（它没有术语部分）。
  Future<void> setDictionaryKanjiCardCollapseState(
    Dictionary dictionary,
    DictionaryCollapseState state,
  ) => dictionary.hasEmbeddedKanji
      ? dictRepo.setDictionaryKanjiPartCollapseState(dictionary, state)
      : setDictionaryCollapseState(dictionary, state);

  Future<void> toggleDictionaryHidden(Dictionary dictionary) async {
    await dictRepo.toggleDictionaryHidden(
      dictionary,
      JapaneseLanguage.instance.languageCode,
    );
    // toggleDictionaryHidden persists the dict, which fires _onCacheRebuild
    // (_rebuildDictPathsCache) and reloads the engine WITHOUT the now-hidden
    // dictionary (any type, BUG-3454). But a popupJson cached while the dict was still
    // enabled would keep showing its values on the next (cache-hit) lookup, so
    // drop the search caches too — mirrors the delete paths (BUG-171/BUG-177).
    dictRepo.clearDictionaryResultsCache();
  }

  Future<void> deleteDictionaries() async {
    try {
      await clearDictionaryHistory();

      // 删本机行之前取它们的位置与开关，交给同名的服务器目录行接手。
      final List<({String name, int order, bool hidden})> released =
          <({String name, int order, bool hidden})>[
            for (final Dictionary d in dictRepo.dictionaries)
              DictionaryRepository.catalogHandoverOf(d),
          ];
      // Commit the deletion before publishing an empty dictionary set and
      // rebuilding the engine. This must precede directory removal so native
      // mmap views are released first (BUG-171 / BUG-1756).
      await dictRepo.clearDictionaryMetadata();
      // 同 [deleteDictionary]：被删的本机词典遮住的目录行——host 上已没有的忘掉，
      // 还在的接手本机行的位置与开关。
      await dictRepo.releaseCatalogRowsOf(released);

      // 逐个条目删而不是删掉资源根本身：隔离区（删不掉时的落脚点）建在被删目录的
      // 父级，只有这样它才落在资源根下、被启动清理扫到。根目录保留，省掉 recreate。
      if (dictionaryResourceDirectory.existsSync()) {
        for (final FileSystemEntity entity
            in dictionaryResourceDirectory.listSync()) {
          if (entity is Directory) {
            await deleteDictionaryDirectory(
              entity,
              reloadEngine: _rebuildDictPathsCache,
            );
          } else {
            try {
              entity.deleteSync();
            } catch (e, stack) {
              ErrorLogService.instance.log(
                'deleteDictionaries.entry',
                e,
                stack,
              );
            }
          }
        }
      } else {
        dictionaryResourceDirectory.createSync(recursive: true);
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('deleteDictionaries', e, stack);
      FushiToast.show(
        msg: t.dictionaries_delete_failed,
        severity: ToastSeverity.error,
      );
    } finally {
      dictionarySearchAgainNotifier.notifyListeners();
    }
  }

  Future<void> deleteDictionary(Dictionary dictionary) async {
    try {
      await clearDictionaryHistory();
      // 删本机行之前取它此刻的位置与开关（[dictionary] 可能是旧快照），交给同名的
      // 服务器目录行接手。
      final ({String name, int order, bool hidden}) released =
          DictionaryRepository.catalogHandoverOf(
            dictRepo.dictionaries.firstWhere(
              (Dictionary d) => d.name == dictionary.name,
              orElse: () => dictionary,
            ),
          );
      // 顺序不可交换（BUG-1756）：撤 meta 必须先于删目录。
      // [DictionaryRepository.deleteDictionaryMeta] 是「移除内存 cache + 触发
      // _onCacheRebuild（= _rebuildDictPathsCache，引擎重载到不含这本的集合，
      // 连带释放它的 mmap view）+ 清查词缓存 + 删 DB 行」的原子动作。
      //
      // 旧实现绕开它直打 `_database.deleteDictionaryMeta`：DB 行没了、引擎却还
      // 攥着这本词典的文件映射，紧接着的 deleteSync 在 Windows 上必抛
      // ERROR_USER_MAPPED_FILE → catch 弹「删除失败」，而 cache 移除与引擎重载
      // 全在抛出点之后、永不执行。用户看到的就是「提示删除失败，重启后词典却没了」。
      await dictRepo.deleteDictionaryMeta(dictionary.name);
      // 本机那本遮住的同名目录行（各 host，含不查词的）：host 上也已经没有的忘掉，
      // 否则删完冒出一条开着开关、只能「忘掉」的「服务器上已没有」残行；host 上还在
      // 的留着（这本词典就此只在服务器上），并接手本机行的位置与开关——遮住期间它们
      // 不参与重编号，序号早已过时（[DictionaryRepository.releaseCatalogRowsOf]）。
      await dictRepo.releaseCatalogRowsOf(
        <({String name, int order, bool hidden})>[released],
      );

      await deleteDictionaryDirectory(
        Directory(path.join(dictionaryResourceDirectory.path, dictionary.name)),
        // 删完把剩下的词典装回引擎（释放映射时整个引擎被清空了）。
        reloadEngine: _rebuildDictPathsCache,
      );
      // 不再把删除传播到远端（BUG-086 / BUG-1566 那套已退役，BUG-2762）：两条同步
      // 通道都不再自动并集同步词典，远端那份不会被下一轮拉回来；它是用户经设置页
      // 「词典 · 传输」显式放上去的备份，本地删一本不该连坐删掉它。
    } catch (e, stack) {
      ErrorLogService.instance.log('deleteDictionary', e, stack);
      FushiToast.show(
        msg: t.dictionary_delete_failed,
        severity: ToastSeverity.error,
      );
    } finally {
      dictionarySearchAgainNotifier.notifyListeners();
    }
  }

  void clearDictionaryResultsCache() => dictRepo.clearDictionaryResultsCache();

  /// Gets the raw unprocessed entries straight from a dictionary database
  /// given a search term. This will be processed later for user viewing.
  /// True when [text] is exactly one CJK ideograph (a single kanji), counted by
  /// runes so astral-plane characters (CJK Extension B+, encoded as a surrogate
  /// pair in a Dart String) are treated as one character rather than two. Only a
  /// single-kanji lookup is eligible for a kanji-dictionary query; multi-character
  /// terms and kana/latin singletons skip it so the term-lookup path keeps its
  /// current zero-overhead behaviour.
  static bool isSingleKanji(String text) {
    final List<int> runes = text.runes.toList();
    if (runes.length != 1) return false;
    return _isKanjiCodePoint(runes.single);
  }

  /// Unicode block test for Han ideographs (no kana_kit dependency in this
  /// layer). Covers the CJK Unified Ideographs block, its common extensions, and
  /// compatibility ideographs — the same ranges a kanji dictionary indexes.
  static bool _isKanjiCodePoint(int cp) {
    return (cp >= 0x4E00 && cp <= 0x9FFF) || // CJK Unified Ideographs
        (cp >= 0x3400 && cp <= 0x4DBF) || // Extension A
        (cp >= 0x20000 && cp <= 0x2A6DF) || // Extension B
        (cp >= 0x2A700 && cp <= 0x2EBEF) || // Extensions C–F
        (cp >= 0x30000 && cp <= 0x3134F) || // Extensions G–H
        (cp >= 0xF900 && cp <= 0xFAFF) || // CJK Compatibility Ideographs
        (cp >= 0x2F800 && cp <= 0x2FA1F); // Compatibility Ideographs Supplement
  }

  Future<DictionarySearchResult> searchDictionary({
    required String searchTerm,
    required bool searchWithWildcards,
    int? overrideMaximumTerms,
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) => _searchDictionaryInLanguage(
    searchTerm: searchTerm,
    searchWithWildcards: searchWithWildcards,
    overrideMaximumTerms: overrideMaximumTerms,
    useCache: useCache,
    allowRemoteLookup: allowRemoteLookup,
    // 反馈 kEFPY4cuKZ：本机查词在打开的作品带着作品级配置时按那份配置的词典过滤。
    // 这是**本机**查词入口。替对端 / 浏览器扩展 / Yomitan API 查词的
    // [_AppModelRemoteLookupService] 一律直接调 [_searchDictionaryInLanguage]（按请求方
    // 所选配置的视图或 live 设置），不经这里，所以本机作品会话不会漏给它们。
    profileView: WorkProfileScope.instance.lookupView,
  );

  /// [searchDictionary] 加上原文自带的振假名（[rubySpans]，以 [searchTerm] 为坐标系）：
  /// 同匹配长度的候选里，读音与原文 ruby 吻合的排前面（`<ruby>忙<rt>せわ</rt></ruby>しい`
  /// 先出「せわしい」而不是高频的「いそがしい」）。只用来源自带的读音，不推断读音。
  ///
  /// 单独一个入口而不是给 [searchDictionary] 加参数：后者是测试替身普遍覆写的面。
  /// [rubySpans] 为空时与 [searchDictionary] 完全等价。远端查词（remote-first）把对齐后的
  /// 区间随请求带给对端（`ruby` 字段），认识它的对端同样按读音排序。
  @override
  Future<DictionarySearchResult> searchDictionaryWithRuby({
    required String searchTerm,
    required List<FushiRubySpan> rubySpans,
    bool searchWithWildcards = false,
    int? overrideMaximumTerms,
  }) => rubySpans.isEmpty
      ? searchDictionary(
          searchTerm: searchTerm,
          searchWithWildcards: searchWithWildcards,
          overrideMaximumTerms: overrideMaximumTerms,
        )
      : _searchDictionaryInLanguage(
          searchTerm: searchTerm,
          searchWithWildcards: searchWithWildcards,
          overrideMaximumTerms: overrideMaximumTerms,
          rubySpans: rubySpans,
          profileView: WorkProfileScope.instance.lookupView,
        );

  /// 控制通道（fushi_cli / AI 助手）替**本机用户**查词：`dict search`、`anki mine`、`video mine`、`game mine`
  /// （BUG-4321）。与查词页同一条链（[searchDictionary]：远端优先、本机作品级配置），多一个调用方声明的
  /// [lookupLanguage]（null = 本机当前查词语言，与 [searchDictionary] 完全等价）。
  ///
  /// 不能用 [createRemoteLookupService]：那是**替对端 / 浏览器扩展**查词的服务，只查本机词典、不再转问
  /// 已配对的电脑（否则两台互为 host 的设备会互相转发）。瘦客户端（本机没有词典、开着「远端查词」）经它
  /// 查词永远是空的，CLI 制卡的释义因此全空。
  Future<DictionarySearchResult> searchDictionaryForUser({
    required String searchTerm,
    required int maximumTerms,
    bool searchWithWildcards = false,
    String? lookupLanguage,
  }) => _searchDictionaryInLanguage(
    searchTerm: searchTerm,
    searchWithWildcards: searchWithWildcards,
    overrideMaximumTerms: maximumTerms,
    lookupLanguage: lookupLanguage,
    profileView: WorkProfileScope.instance.lookupView,
  );

  /// [searchDictionary] 的本体，多一个 [lookupLanguage]：替对端查词时传对端声明的查词
  /// 语言（见 [effectiveLookupLanguage]）；本机查词为 null，按本机当前查词语言。
  ///
  /// 不把 [lookupLanguage] 加到公开的 [searchDictionary] 上：那是测试替身普遍覆写的
  /// 面，加参数会让全部替身失配。只有同库的 [_AppModelRemoteLookupService] 用它。
  Future<DictionarySearchResult> _searchDictionaryInLanguage({
    required String searchTerm,
    required bool searchWithWildcards,
    int? overrideMaximumTerms,
    bool useCache = true,
    bool allowRemoteLookup = true,
    String? lookupLanguage,
    bool? requestedScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    ProfileSettingsView? profileView,
    DictionaryLookupFilters? filtersOverride,
  }) async {
    final String rawSearchTerm = searchTerm;
    searchTerm = normalizeSearchTerm(
      searchTerm,
      emojiRegex: _emojiRegex,
      punctuationRegex: _punctuationRegex,
      loneSurrogateRegex: _loneSurrogateRegex,
    );
    rubySpans = alignRubySpansToSearchTerm(
      raw: rawSearchTerm,
      normalized: searchTerm,
      spans: rubySpans,
      punctuationRegex: _punctuationRegex,
    );

    if (searchTerm.trim().isEmpty) {
      return DictionarySearchResult(searchTerm: searchTerm);
    }

    final int effectiveMaxTerms = overrideMaximumTerms ?? maximumTerms;
    // 全部查词 host 都已判为不可达（BUG-4692）：远端这一路根本不发起，本机结果不等它。
    // 恢复由后台探测 / 目录刷新发现，下一次查词立刻重新并发远端。
    final bool tryRemoteFirst =
        allowRemoteLookup &&
        remoteLookupEnabled &&
        !_remoteDictionaryLookupKnownDead;
    // 远端（已配对电脑 / 服务器）与本地**并发**发起，两边都有结果时**合并**成一份
    // （用户 2026-11-09 拍板，[mergeDictionarySearchResults]）：以前远端一给结果就只用
    // 远端，本机装的词典（Jitendex、频率词典…）随之从弹窗里消失。以前是先等远端（最坏
    // 3s × 候选数的传输超时）再开始本地，两段时间串起来。
    final Future<DictionarySearchResult?>? remote = tryRemoteFirst
        ? _searchRemoteDictionary(
            searchTerm: searchTerm,
            searchWithWildcards: searchWithWildcards,
            maximumTerms: effectiveMaxTerms,
            lookupLanguage: lookupLanguage,
            rubySpans: rubySpans,
            profileView: profileView,
          )
        : null;
    final Future<_LocalDictionaryLookup> local = _searchLocalDictionary(
      searchTerm: searchTerm,
      effectiveMaxTerms: effectiveMaxTerms,
      useCache: useCache,
      lookupLanguage: lookupLanguage,
      requestedScriptVariants: requestedScriptVariants,
      rubySpans: rubySpans,
      profileView: profileView,
      filtersOverride: filtersOverride,
    );
    if (remote != null) {
      final DictionarySearchResult? remoteResult = await remote;
      if (remoteResult != null) {
        final _LocalDictionaryLookup localLookup;
        try {
          localLookup = await local;
        } catch (e, stack) {
          // 本机这份失败不拖垮远端已给出的结果（与以前「远端命中就不看本地」同口径），
          // 但要留痕。
          ErrorLogService.instance.log('localDictionaryLookup', e, stack);
          return markRemoteDictionarySearchResultAsync(remoteResult);
        }
        final DictionarySearchResult? localResult = localLookup.result;
        // 本机未命中 / 引擎未就绪：只有远端那份——弹窗释义照样打上服务器来源标记
        // （与合并结果同一口径，popup.js 画服务器小图标）。
        if (localResult == null) {
          return markRemoteDictionarySearchResultAsync(remoteResult);
        }
        // 合并结果不进缓存（远端结果本来就不缓存）；本机那份已在
        // [_searchLocalDictionary] 里照旧写进本机缓存。
        final DictionaryLookupFilters filters =
            filtersOverride ??
            profileView?.lookupFilters ??
            dictRepo.lookupFilters;
        // 去重名单 = 本机这次**真能查出来**的词典：引擎术语桶里的（激活配置或当前作品
        // 会话视图开着、目录在且已物化，[DictionaryRepository.engineTermDictionaryNames]）∩ 这次
        // 查词视图开着的。只按视图开关算会把「工作配置开着、激活配置关着」或目录
        // 缺失 / 未物化的词典也当成本机已有，服务器那份被去重丢掉，整本消失。
        final Set<String> engineNames = dictRepo.engineTermDictionaryNames;
        final Set<String> localDictionaryNames = <String>{
          for (final Dictionary d
              in profileView?.dictionaries ?? dictRepo.dictionaries)
            if (!d.isHidden(JapaneseLanguage.instance) &&
                engineNames.contains(d.name))
              d.name,
        };
        // 大结果的合并（两份弹窗文档整份编解码）在后台 isolate 里做，见
        // [mergeDictionarySearchResultsAsync]。
        return (await mergeDictionarySearchResultsAsync(
          local: localResult,
          remote: remoteResult,
          dictionaryOrder: filters.termDictionaryOrder,
          localDictionaryNames: localDictionaryNames,
          maximumTerms: effectiveMaxTerms,
          localDictionaryStyles: FushiDicts.dictionaryStyles,
        ))!;
      }
    }

    final _LocalDictionaryLookup localLookup = await local;
    final DictionarySearchResult? localResult = localLookup.result;
    if (localResult != null) return localResult;
    // 引擎未就绪：与旧实现「引擎未初始化直接返回空结果」同口径，不再去问远端。
    if (localLookup.isTerminal) {
      return DictionarySearchResult(searchTerm: searchTerm);
    }
    if (allowRemoteLookup && !tryRemoteFirst) {
      final DictionarySearchResult? remoteResult =
          await _searchRemoteDictionary(
            searchTerm: searchTerm,
            searchWithWildcards: searchWithWildcards,
            maximumTerms: effectiveMaxTerms,
            lookupLanguage: lookupLanguage,
            rubySpans: rubySpans,
            profileView: profileView,
          );
      if (remoteResult != null) {
        return remoteResult;
      }
    }
    return DictionarySearchResult(searchTerm: searchTerm);
  }

  /// [searchDictionary] 的本机部分：结果缓存 → 后台查词 isolate。
  ///
  /// 原生 lookup、FFI 结构转 Dart、[buildResultFromLookup]、[buildPopupJsonFromLookup]、
  /// 汉字桶查询整段在常驻后台 isolate 里跑
  /// （[FushiDicts.lookupInBackground]），UI isolate 只发请求、收成品——以前这段在
  /// UI isolate 上同步跑，每次查词 10-60ms。
  ///
  /// 🔴 引擎上限 == 本次真正要消费的词头预算（[effectiveMaxTerms]，BUG-1307）：
  /// `lookup.cpp` 在 `partial_sort` + `resize(max_results)` **之后**才逐条解压
  /// glossary，传大于预算的上限就是在整条链路最贵的一段上白解压。后台原始结果缓存
  /// 的键（[buildFfiLookupCacheKey]）同样带这个上限，load-more 才不会命中短结果集。
  ///
  /// 汉字桶与 term 索引正交（TODO-094 S4）：单个汉字（[isSingleKanji]）时后台顺带
  /// 查汉字桶，结果经 `withKanjiResults(...)` 挂在词条结果上；没有词条命中时返回
  /// 带 `kanjiResults: kanjiResults` 的纯汉字结果，照常缓存。
  ///
  /// [profileView]（反馈 biLEesNqWb）：按某个非激活配置查——词典过滤 / 顺序、简繁回落
  /// 的默认内容语言都取它，缓存键带它的命名空间；null = App 当前生效的设置（键不变）。
  ///
  /// [filtersOverride]：替对端查词时按**请求方**的词典选择改写过的过滤
  /// （[DictionaryLookupFilters.forRequesterConfig]）。给了就用它查，缓存键另加它的
  /// 指纹命名空间（[_requesterFiltersNamespace]），不与本机 / 配置视图的结果串键。
  Future<_LocalDictionaryLookup> _searchLocalDictionary({
    required String searchTerm,
    required int effectiveMaxTerms,
    required bool useCache,
    String? lookupLanguage,
    bool? requestedScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    ProfileSettingsView? profileView,
    DictionaryLookupFilters? filtersOverride,
  }) async {
    // maxTerms 与 maxResults 现在恒等（引擎上限已对齐词头预算），键格式保持不变以免
    // 旧键格式守卫漂移。
    final bool simpToTrad = lookupChineseSimpToTradFor(
      lookupLanguage,
      prefs: profileView?.prefs,
      filters: filtersOverride ?? profileView?.lookupFilters,
      requestedScriptVariants: requestedScriptVariants,
    );
    // 扫描窗口只取一次：缓存键与交给引擎的是同一个值（反馈 ezCjUoU2QM）。
    final int scanLength = FushiDicts.scanLength;
    // 原文振假名改变同长度候选的先后：带 ruby 的查询单独成键（无 ruby 时后缀为空，
    // 键与此前逐字相同）。
    final String cacheKey =
        (profileView?.lookupCacheNamespace ?? '') +
        _requesterFiltersNamespace(filtersOverride) +
        buildSearchCacheKey(
          term: searchTerm,
          maxTerms: effectiveMaxTerms,
          maxResults: effectiveMaxTerms,
          scanLength: scanLength,
          chineseSimpToTrad: simpToTrad,
        ) +
        rubySpansCacheSuffix(rubySpans);
    final DictionarySearchResult? cached = dictRepo.getCachedSearch(cacheKey);
    if (useCache && cached != null) {
      return _LocalDictionaryLookup(cached);
    }

    if (!FushiDicts.isInitialized) {
      return const _LocalDictionaryLookup.finalEmpty();
    }

    final DictionaryLookupFilters filters =
        filtersOverride ?? profileView?.lookupFilters ?? dictRepo.lookupFilters;
    // 查询在飞期间词典集合可能变了、缓存已清：回来时代次不同就不写缓存。
    final int cacheEpoch = dictRepo.resultsCacheEpoch;
    final FushiLookupOutcome? outcome = await FushiDicts.instance
        .lookupInBackground(
          FushiLookupRequest(
            text: searchTerm,
            maxResults: effectiveMaxTerms,
            scanLength: scanLength,
            includeKanji: isSingleKanji(searchTerm),
            hiddenDictionaries: filters.hiddenDictionaryNames,
            // 纯汉字词典的排除单独一个集合：hiddenDictionaries 是术语开关，混合
            // 词典可以「术语关、汉字开」（BUG-3573），按它剔汉字结果会误删。
            hiddenKanjiDictionaries: filters.hiddenKanjiDictionaryNames,
            dictionaryOrder: filters.termDictionaryOrder,
            ffiCacheMaxBytes: dictRepo.ffiLookupCacheBudgetBytes,
            chineseSimpToTrad: simpToTrad,
            rubySpans: rubySpans,
          ),
        );
    // 后台关停（disposeInstance）时还没开始的请求以 superseded 结束：没有结果，也
    // 不得当成「查不到」写缓存。
    if (outcome == null || outcome.superseded) {
      return const _LocalDictionaryLookup.finalEmpty();
    }
    final DictionarySearchResult? result = outcome.result;
    if (result == null) return const _LocalDictionaryLookup.noMatch();
    if (dictRepo.resultsCacheEpoch == cacheEpoch) {
      dictRepo.cacheSearchResult(cacheKey, result);
    }
    return _LocalDictionaryLookup(result);
  }

  /// [_searchLocalDictionary] 的 `filtersOverride` 缓存键命名空间；没有覆盖时为空串
  /// （键与此前逐字相同）。
  static String _requesterFiltersNamespace(DictionaryLookupFilters? filters) =>
      filters == null ? '' : 'xrequester:${filters.fingerprint}|';

  /// 词典服务器可达性的唯一真相源（BUG-4692）：查词客户端按它跳过判死的 host、把
  /// 每次往返的结局写回去；目录服务（[_remoteDictionaryCatalog]）拉清单的结局也写进
  /// 同一份，并挂上后台再探测。弹窗进程没有目录服务，后台再探测由查词客户端承担
  /// （[_probeRemoteDictionaryHost]），两个进程的查词路径都不在已知死掉的 host 上等。
  final RemoteDictionaryReachability _remoteDictionaryReachability =
      RemoteDictionaryReachability();

  /// 开着查词的 host 全部判为不可达：远端这一路已知是死的。
  bool get _remoteDictionaryLookupKnownDead =>
      _dictionaryRepoReady &&
      _remoteDictionaryReachability.allSkipped(dictRepo.remoteLookupHostIds);

  /// 测试可见：查词此刻是否因可达性追踪而整路跳过远端。
  @visibleForTesting
  bool get isRemoteDictionaryInFailureCooldown =>
      _remoteDictionaryLookupKnownDead;

  /// 测试可见：与目录服务共用的可达性追踪（测试拿它构造目录服务，验证两边同一份）。
  @visibleForTesting
  RemoteDictionaryReachability get remoteDictionaryReachabilityForTesting =>
      _remoteDictionaryReachability;

  /// 远端查词客户端：跨查词复用同一个实例，host 词典样式按 `stylesRevision` 指纹
  /// 只整表下发一次（BUG-3612，复用 BUG-3425 的门控）。每次查词新建实例的话指纹
  /// 缓存随实例丢掉，等于每次都整表重下。数据库或 http client 换了（恢复备份 /
  /// dispose 后重建）就跟着重建，不把旧连接留在里面。
  FushiRemoteLookupClient? _remoteDictionaryLookupClient;
  FushiDatabase? _remoteDictionaryLookupDatabase;
  http.Client? _remoteDictionaryLookupHttpClient;

  FushiRemoteLookupClient get _remoteDictionaryLookup {
    final http.Client httpClient = _remoteLookupClient;
    final FushiRemoteLookupClient? cached = _remoteDictionaryLookupClient;
    if (cached != null &&
        identical(_remoteDictionaryLookupDatabase, _database) &&
        identical(_remoteDictionaryLookupHttpClient, httpClient)) {
      return cached;
    }
    _remoteDictionaryLookupDatabase = _database;
    _remoteDictionaryLookupHttpClient = httpClient;
    return _remoteDictionaryLookupClient = FushiRemoteLookupClient(
      repo: SyncRepository(_database),
      httpClient: _remoteLookupClient,
      trackDictionaryStyles: true,
      skipDictionaryHost: _remoteDictionaryReachability.shouldSkip,
    );
  }

  /// 没有目录服务的进程（`:popup` / 悬浮词典 engine）挂给 [_remoteDictionaryReachability]
  /// 的后台再探测：查词客户端用短预算拉一次目录清单，结局照常记回追踪器。主进程由
  /// 目录服务的 [RemoteDictionaryCatalogService.probeHost] 承担（探通顺带对账）。
  Future<void> _probeRemoteDictionaryHost(String hostId) =>
      _remoteDictionaryLookup.probeDictionaryHost(hostId);

  /// 每台 host 最近一次是否套用了本端发去的词典选择（见
  /// [FushiRemoteLookupClient.dictionaryConfigAppliedByHost]），UI 据此提示老 host。
  Map<String, bool> get remoteDictionaryConfigAppliedByHost =>
      _remoteDictionaryLookupClient?.dictionaryConfigAppliedByHost ??
      const <String, bool>{};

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
            db: session.database,
            syncRepository: syncRepository,
            transport: InterconnectPostTransport(
              repo: syncRepository,
              httpClient: _remoteLookupClient,
            ),
            dictionaries: dictRepo,
            reachability: _remoteDictionaryReachability,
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

  /// 本端生效配置对 [candidate] 这台 host 的词典选择，随远端查词请求的 `dictionaries`
  /// 字段发出；host 只按它排除与排序，不需要知道配置是什么。[profileView] 非 null 时用
  /// 作品 / 扩展所选的配置视图，否则用激活配置。null = 没有可说的（请求体与旧版相同）。
  ///
  /// 普通远端查词、游戏串流与视频遥控查词共用这一份：用户在词典管理里对这台 host 做的
  /// 隐藏与排序在三条路径上一致生效（拍板台 pr3602：尊重接收端的选择）。
  ///
  /// 词典仓库未就绪（启动早期、重建窗口）且没给 [profileView] 时返回 null：本端此刻
  /// 说不出选择，请求按旧版形状发、host 用自己的配置。不能去碰 late 的 [dictRepo]——
  /// 那会让整次远端查词抛 LateInitializationError（遥控 / 串流查词直接失败），与
  /// [lookupViewDictionaries] 同一条就绪门。
  RemoteLookupDictionaryConfig? remoteLookupDictionaryConfigFor(
    FushiClientUrl candidate, {
    ProfileSettingsView? profileView,
  }) {
    final String hostId = remoteDictionaryHostIdOf(candidate);
    if (profileView != null) return profileView.filtersForHost(hostId);
    if (!_dictionaryRepoReady) return null;
    return dictRepo.filtersForHost(hostId);
  }

  Future<DictionarySearchResult?> _searchRemoteDictionary({
    required String searchTerm,
    required bool searchWithWildcards,
    required int maximumTerms,
    String? lookupLanguage,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    ProfileSettingsView? profileView,
  }) async {
    if (!remoteLookupEnabled) return null;
    // 全部查词 host 都已判为不可达时直接短路（BUG-1302 / BUG-4692）：不短路的话设备
    // 离线/换网/休眠时每次查词都要重付一遍「3s × 候选数」的传输层超时。只有部分 host
    // 判死时由客户端逐 host 跳过（[RemoteDictionaryReachability.shouldSkip]）。
    if (_remoteDictionaryLookupKnownDead) return null;
    try {
      // await 必须收进 try：原实现直接 return 未 await 的 Future，catch 只能抓
      // 同步 throw，异步错误全部漏出成 uncaught（音频路径 lookupRemoteAudio 已
      // 修过同一处写法，词典路径此前遗留）。
      // BUG-3612：结果由电脑查出，弹窗却在本机渲染、Glossary 也在本机导出——
      // 客户端开着 `trackDictionaryStyles`，结果随附电脑的词典样式
      // （[DictionarySearchResult.remoteDictionaryStyles]）。
      // 带上本机这次查词的语言：对端按它（而不是对端自己正在读的内容）决定是否开
      // 简体 → 繁體回落。语言未知时不带，对端按旧行为。
      final DictionarySearchResult? result = await _remoteDictionaryLookup
          .searchDictionary(
            term: searchTerm,
            wildcards: searchWithWildcards,
            maximumTerms: maximumTerms,
            language: effectiveLookupLanguage(requested: lookupLanguage),
            // 本机用户的简繁互查开关（不是最终结论）：对端用它代替自己的开关，语言未知时
            // 看对端的词典——瘦客户端本机可能一本中文词典都没有。
            chineseScriptVariants:
                (profileView?.prefs ?? prefsRepo).lookupChineseScriptVariants,
            // 原文振假名（已对齐到清洗后的 searchTerm）；空时不发字段。
            rubySpans: rubySpans,
            // 本端生效配置（作品 / 扩展所选配置视图，否则激活配置）对每台 host 的词典
            // 选择：host 只按它排除与排序，不需要知道配置是什么。
            dictionaryConfigFor: (FushiClientUrl candidate) =>
                remoteLookupDictionaryConfigFor(
                  candidate,
                  profileView: profileView,
                ),
          );
      // 每台 host 的可达 / 不可达已由传输层经全局上报点逐候选记进 [_remoteDictionaryReachability]。
      return result;
    } on RemoteLookupUnreachableError catch (e, stack) {
      // 首次发现全部不可达（之后的查词直接跳过，见上）。
      ErrorLogService.instance.log('remoteDictionaryLookup', e, stack);
      return null;
    } catch (e, stack) {
      ErrorLogService.instance.log('remoteDictionaryLookup', e, stack);
      return null;
    }
  }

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
    if (isFirstTimeSetup) {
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
    if (isMigrationReadonly) {
      FushiToast.show(msg: t.migration_readonly_note);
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
    unawaited(initialiseAudioHandler());

    _currentMediaSource = mediaSource;
    if (item != null) {
      _currentMediaItem = item;
    }
    // TODO-1375：把「媒体已打开」推给可靠通知源，让 macOS 根 sidebar 隐藏（阅读全宽）。
    mediaOpenNotifier.value = true;

    _overrideDictionaryColor = null;
    _overrideDictionaryTheme = null;

    if (ReaderFushiSource.instance.keepScreenAwake) {
      await setScreenWakelock(enable: true, source: 'openMedia');
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

    if (recordHistory && item != null && mediaSource.implementsHistory) {
      addMediaItem(item);
    }

    final ctx = _ctx;
    if (ctx == null || !ctx.mounted) return;
    final Future<dynamic> routeDone;
    if (pushReplacement) {
      routeDone = Navigator.pushReplacement(
        ctx,
        adaptivePageRoute(
          context: ctx,
          builder: (context) =>
              launchPageBuilder?.call() ??
              mediaSource.buildLaunchPage(
                item: item,
                initialBookmarkJump: initialBookmarkJump,
              ),
        ),
      );
    } else {
      routeDone = Navigator.push(
        ctx,
        adaptivePageRoute(
          context: ctx,
          builder: (context) =>
              launchPageBuilder?.call() ??
              mediaSource.buildLaunchPage(
                item: item,
                initialBookmarkJump: initialBookmarkJump,
              ),
        ),
      );
    }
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
    await setScreenWakelock(enable: false, source: 'closeMedia');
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

    if (_shouldKillMediaOnPop) {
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

  Future<void> openPopupDictionaryLookup({required String searchTerm}) async {
    final String trimmed = searchTerm.trim();
    if (trimmed.isEmpty) return;
    if (!isAndroidPlatform) {
      final ctx = _ctx;
      if (ctx == null || !ctx.mounted) return;
      await showAppDialog(
        context: ctx,
        builder: (dialogContext) => FushiDialogFrame(
          maxWidth: 520,
          maxHeightFactor: 0.80,
          insetPadding: const EdgeInsets.all(24),
          scrollable: false,
          child: PopupDictionaryPage(
            searchTerm: trimmed,
            closeInApp: () => Navigator.of(dialogContext).pop(),
          ),
        ),
      );
      return;
    }
    final Uri uri = Uri(
      scheme: 'fushi',
      host: 'lookup',
      queryParameters: {'word': trimmed},
    );
    final bool launched = await launchUrl(uri);
    if (!launched) {
      debugPrint('[fushi] Failed to launch popup dictionary for: $trimmed');
    }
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

    segmentedText ??= JapaneseLanguage.instance.textToWords(sourceText);
    final ctx = _ctx;
    if (ctx == null) return;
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

  void addToSearchHistory({
    required String historyKey,
    required String searchTerm,
  }) => mediaHistoryRepo.addToSearchHistory(
    historyKey: historyKey,
    searchTerm: searchTerm,
  );

  Future<void> removeFromSearchHistory({
    required String historyKey,
    required String searchTerm,
  }) => mediaHistoryRepo.removeFromSearchHistory(
    historyKey: historyKey,
    searchTerm: searchTerm,
  );

  void clearSearchHistory({required String historyKey}) =>
      mediaHistoryRepo.clearSearchHistory(historyKey: historyKey);

  List<String> getSearchHistory({required String historyKey}) =>
      mediaHistoryRepo.getSearchHistory(historyKey: historyKey);

  bool isTermInSearchHistory({
    required String historyKey,
    required String searchTerm,
  }) => mediaHistoryRepo.isTermInSearchHistory(
    historyKey: historyKey,
    searchTerm: searchTerm,
  );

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

  void clearStash() => mediaHistoryRepo.clearStash();
  List<String> getStash() => mediaHistoryRepo.getStash();
  bool isTermInStash(String searchTerm) =>
      mediaHistoryRepo.isTermInStash(searchTerm);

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

  void updateDictionaryResultScrollIndex({
    required DictionarySearchResult result,
    required int newIndex,
  }) => dictRepo.updateDictionaryResultScrollIndex(
    result: result,
    newIndex: newIndex,
  );

  /// 从查词历史里移除一条（首页查词左栏行尾「⋯」菜单）。
  void removeFromDictionaryHistory({required String searchTerm}) {
    dictRepo.removeHistoryResult(searchTerm);
    dictionaryEntriesNotifier.notifyListeners();
  }

  Future<void> clearDictionaryHistory() async {
    await dictRepo.clearDictionaryHistory();
    dictionaryEntriesNotifier.notifyListeners();
  }

  // ── media item CRUD (delegated to MediaHistoryRepository) ───────────

  void addMediaItem(MediaItem item) => mediaHistoryRepo.addMediaItem(item);

  void updateMediaItem(MediaItem item) =>
      mediaHistoryRepo.updateMediaItem(item);

  void removeFromReadingList(String mediaIdentifier) =>
      mediaHistoryRepo.removeFromReadingList(mediaIdentifier);

  Future<void> deleteMediaItem(MediaItem item) async {
    MediaSource mediaSource = item.getMediaSource(appModel: this);
    await mediaSource.clearOverrideValues(appModel: this, item: item);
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
    String uniqueKey = _getPref(
      'current_source/${mediaType.uniqueKey}',
      defaultValue: fallbackSource.uniqueKey,
    );

    return mediaSources[mediaType]![uniqueKey] ?? fallbackSource;
  }

  /// For a given [MediaType], set the selected media source.
  void setCurrentSourceForMediaType({
    required MediaType mediaType,
    required MediaSource mediaSource,
  }) {
    _setPref('current_source/${mediaType.uniqueKey}', mediaSource.uniqueKey);
  }

  List<MediaItem> getMediaTypeHistory({required MediaType mediaType}) =>
      mediaHistoryRepo.getMediaTypeHistory(mediaTypeKey: mediaType.uniqueKey);

  List<MediaItem> getMediaSourceHistory({required MediaSource mediaSource}) =>
      mediaHistoryRepo.getMediaSourceHistory(
        mediaSourceKey: mediaSource.uniqueKey,
      );

  /// Returns the last navigated directory the user used for picking a file for a
  /// certain media type.
  Directory? getLastPickedDirectory(MediaType type) {
    String path = _getPref(
      '${type.uniqueKey}/last_picked_file',
      defaultValue: '',
    );
    if (path.isEmpty) {
      return null;
    }

    Directory directory = Directory(path);
    if (!directory.existsSync()) {
      return null;
    }
    return directory;
  }

  /// Returns the last navigated directory the user used for picking a file for a
  /// certain media type.
  void setLastPickedDirectory({
    required MediaType type,
    required Directory directory,
  }) {
    _setPref('${type.uniqueKey}/last_picked_file', directory.path);
  }

  /// Returns valid file picker directories. If there is a last picked directory for
  /// a media type, this will be included as first on the list. Otherwise, external
  /// root directories will be included.
  Future<List<Directory>> getFilePickerDirectoriesForMediaType(
    MediaType type,
  ) async {
    List<Directory> directories = [];
    Directory? lastPickedDirectory = getLastPickedDirectory(type);
    if (lastPickedDirectory != null) {
      directories.add(lastPickedDirectory);
    }

    final List<String> defaultPaths = await platformServices.directory
        .getDefaultPickerDirectories();
    for (final String dirPath in defaultPaths) {
      final Directory directory = Directory(dirPath);
      if (!directories.contains(directory)) {
        directories.add(directory);
      }
    }

    return directories;
  }

  // ── player preferences (delegated to PreferencesRepository) ─────────

  bool get playerHardwareAcceleration => prefsRepo.playerHardwareAcceleration;
  void setPlayerHardwareAcceleration({required bool value}) =>
      prefsRepo.setPlayerHardwareAcceleration(value: value);

  // TODO-702：有声书退出即停（默认）/ 后台续播（可选）。转发偏好仓库。
  bool get audiobookBackgroundPlay => prefsRepo.audiobookBackgroundPlay;
  Future<void> setAudiobookBackgroundPlay({required bool value}) =>
      prefsRepo.setAudiobookBackgroundPlay(value: value);

  int get audiobookJumpThresholdSec => prefsRepo.audiobookJumpThresholdSec;
  Future<void> setAudiobookJumpThresholdSec(int value) =>
      prefsRepo.setAudiobookJumpThresholdSec(value);

  bool get audiobookAutoTranscribe => prefsRepo.audiobookAutoTranscribe;
  Future<void> setAudiobookAutoTranscribe({required bool value}) =>
      prefsRepo.setAudiobookAutoTranscribe(value: value);

  bool get audiobookAutoTranscribeWithoutText =>
      prefsRepo.audiobookAutoTranscribeWithoutText;
  Future<void> setAudiobookAutoTranscribeWithoutText({required bool value}) =>
      prefsRepo.setAudiobookAutoTranscribeWithoutText(value: value);

  bool get audiobookFolderImportTranscribe =>
      prefsRepo.audiobookFolderImportTranscribe;
  Future<void> setAudiobookFolderImportTranscribe({required bool value}) =>
      prefsRepo.setAudiobookFolderImportTranscribe(value: value);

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

  Stream<MediaPlayIntent> get playIntentStream => audioCtrl.playIntentStream;
  Stream<Duration> get seekStream => audioCtrl.seekStream;
  Stream<void> get rewindStream => audioCtrl.rewindStream;
  Stream<void> get fastForwardStream => audioCtrl.fastForwardStream;
  Stream<void> get skipNextStream => audioCtrl.skipNextStream;
  Stream<void> get skipPreviousStream => audioCtrl.skipPreviousStream;
  Stream<void> get toggleFloatingLyricStream =>
      audioCtrl.toggleFloatingLyricStream;

  FushiAudioHandler? get audioHandler => audioCtrl.audioHandler;

  Future<void> initialiseAudioHandler() => audioCtrl.initialiseHandler();

  // ── 作品级配置会话（反馈 kEFPY4cuKZ） ─────────────────────────────────

  Future<void> _workProfileScopeReload = Future<void>.value();

  /// 最近一次作品级配置会话变化后的缓存重读完成时（进入作品的入口等它再读阅读器设置）。
  Future<void> get workProfileScopeSettled => _workProfileScopeReload;

  /// [WorkProfileScope] 装上 / 撤下会话：按串行顺序重读按偏好建的内存缓存。全局偏好表从未
  /// 被改动，这里只是让缓存改看「全局 + 当前会话」的叠加结果（离开作品 = 叠加层没了）。
  void _onWorkProfileScopeChanged() {
    _workProfileScopeReload = _workProfileScopeReload
        .then((_) => _reloadForWorkProfileScope())
        .catchError((Object e, StackTrace stack) {
          ErrorLogService.instance.log('workProfileScopeReload', e, stack);
        });
  }

  Future<void> _reloadForWorkProfileScope() async {
    await ReaderFushiSource.instance.refreshPreferencesFromDb();
    await ReaderFushiSource.readerSettings?.refreshFromDb();
    prefsRepo.notifyWorkProfileScopeChanged();
    // 主题键（[ThemeNotifier.isProfileThemePrefKey]）的生效值换了一份：重建主题。
    themeNotifier.onWorkProfileScopeChanged();
    // 弹窗进程不承载 App 界面字体 / 有声书悬浮字幕（那些只在主进程里装配）。
    if (!_isDictionaryPopupProcess) {
      // 字体随作品配置走：界面 / 视频字幕 / 游戏文本 / 复习卡面的字体链按新会话重新解析。
      await refreshAppFont();
      if (audiobookSession.isActive && showFloatingLyric) {
        await audiobookSession.applyFloatingLyricStyle();
      }
    }
    // 查词视图换了一份：引擎装载集合（激活配置 ∪ 作品会话视图）跟着重排，否则作品配置
    // 开着、激活配置关着的词典不在引擎里，作品里一个词都查不到（反馈 r9SgiayKxa）。
    // 弹窗进程也有自己的引擎，同样要重排。装载集合没变（多数情况：作品配置开着的是激活
    // 配置的子集；弹窗进程每次镜像会话写入）就不动引擎、不清缓存（查词缓存键带视图命名空间）。
    // 变了就在这里分批让出地装完，不把同步全量装载推给下一次查词；按旧集合算出的结果
    // 装完后一并作废（与词典开关切换走 `_onCacheRebuild` 清缓存同口径）。
    if (_dictionaryRepoReady && await _rescheduleDictsForLookupView()) {
      await FushiDicts.loadPendingAsync();
      dictRepo.clearDictionaryResultsCache();
    }
  }

  /// 本实例跑在 Android `:popup` 进程 / 悬浮词典 engine（[initialiseForDictionaryPopup]）里。
  bool _isDictionaryPopupProcess = false;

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
      ),
    );
    await _workProfileScopeReload;
  }

  // ── 进程级常驻有声书会话编排（TODO-291 阶段2） ─────────────────────────

  /// app 级（无 reader）悬浮窗样式：M3E 配色取当前 app 明暗下的配色方案。reader
  /// attach 时会用 reader 明暗的同一套构造覆盖（`_readerFloatingLyricStyle`）。
  FloatingLyricStyle _appLevelFloatingLyricStyle() {
    return buildFloatingLyricStyle(
      theme: themeMode == ThemeMode.dark ? darkTheme : theme,
      settings: floatingLyricStyleSettings(),
    );
  }

  /// 悬浮字幕设置快照（两个样式构造点共用；[fontSize] 供快捷设置即时预览覆盖）。
  FloatingLyricStyleSettings floatingLyricStyleSettings({double? fontSize}) =>
      FloatingLyricStyleSettings.fromPreferences(
        prefsRepo,
        fontSize: fontSize,
        font: _floatingLyricNativeFont(),
      );

  /// 悬浮字幕字体（`FontTarget.floatingLyric` 第一条可用 ttf/otf/ttc）。只有
  /// 桌面原生窗（Windows / macOS / Linux）吃字体；阅读器设置尚未加载时返回 null（原生用
  /// 默认字族）。
  ({String family, String? path})? _floatingLyricNativeFont() {
    if (!isFontTargetAvailableOnPlatform(FontTarget.floatingLyric)) return null;
    final ReaderSettings? settings = ReaderFushiSource.readerSettings;
    if (settings == null) return null;
    return AppFontLoader.resolveForNativeOverlay(
      settings.floatingLyricFonts,
      allowedDirectories: <String>[
        AppStorageArea.customFonts.pathUnder(appDirectory.path),
      ],
    );
  }

  FloatingLyricWindowRect? _floatingLyricWindowRect() {
    final String raw = prefsRepo.floatingLyricWindowRect;
    if (raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      return FloatingLyricWindowRect.fromMap(decoded);
    } on FormatException {
      return null;
    }
  }

  /// 用户拖动 / 拖角缩放后记住矩形。拖出来的宽度就是用户要的宽度，所以「宽度」
  /// 偏好回到 0（= 不再强制改窗宽），否则下一次样式推送会把窗宽弹回旧值。
  Future<void> _persistFloatingLyricWindowRect(
    FloatingLyricWindowRect rect,
  ) async {
    await prefsRepo.setFloatingLyricWindowRect(jsonEncode(rect.toMap()));
    if (prefsRepo.floatingLyricWidth != 0) {
      await prefsRepo.setFloatingLyricWidth(0);
    }
  }

  /// 通知栏「悬浮字幕」custom action / 设置开关翻转悬浮窗（含偏好读写）。返回 false
  /// 表示开启失败（如缺 overlay 权限）。
  Future<bool> toggleFloatingLyricFromControls() async {
    final bool currentlyOn = showFloatingLyric;
    final bool ok = await audiobookSession.toggleFloatingLyric(
      currentlyOn: currentlyOn,
    );
    if (!ok) return false;
    await setShowFloatingLyric(!currentlyOn);
    notifyListeners();
    return true;
  }

  /// 书架长按「悬浮字幕」入口：启动该书的后台听书会话（无正在播则用该书启动；已有
  /// 别的书在播则顶掉切到该书）。同时打开悬浮窗偏好并拉起悬浮窗。返回结果供 UI 提示。
  Future<BackgroundListenResult> startBackgroundListening(
    String bookKey,
  ) async {
    await initialiseAudioHandler();
    final AudiobookSessionLauncher launcher = newAudiobookSessionLauncher();
    final AudiobookSessionStartRequest? req = await launcher.resolve(bookKey);
    if (req == null) {
      return BackgroundListenResult.noAudio;
    }
    // 开启悬浮窗偏好，让 session.start 的 _startBackgroundSurfaces 自动拉起悬浮窗。
    if (!showFloatingLyric) {
      await setShowFloatingLyric(true);
    }
    try {
      final controller = await audiobookSession.start(
        info: req.info,
        audioFiles: req.audioFiles,
        prefs: req.prefs,
        persist: req.persist,
        // 灌全书 cue：后台听书无 reader 喂 cue，否则悬浮窗推空串（TODO-354 根因②）。
        cues: req.cues,
        remote: req.remote,
        companion: req.companion,
      );
      if (controller == null) return BackgroundListenResult.loadFailed;
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AppModel.startBackgroundListening',
        e,
        stack,
      );
      return BackgroundListenResult.loadFailed;
    }
    // 无正在播则用该书开播（用户决策④：无正在播 → 用该书启动）。
    final controller = audiobookSession.controller;
    if (controller != null && !controller.isPlaying) {
      await controller.play();
    }
    notifyListeners();
    return BackgroundListenResult.started;
  }

  /// 停止后台听书会话（迷你条 / 悬浮窗关闭 → 完全停止）。
  Future<void> stopBackgroundListening() async {
    await audiobookSession.stop();
    if (showFloatingLyric) {
      await setShowFloatingLyric(false);
    }
    notifyListeners();
  }

  /// 首页「正在听书」迷你条「回到书」：打开当前后台会话所属书的 reader 页。
  /// 重建 MediaItem（迷你条手头无现成 item）；解析不到（如 standalone SRT 无 EPUB 行）
  /// 时静默不导航（迷你条仍可用 stop / 状态显示）。
  Future<void> openBackgroundListeningBook(WidgetRef ref) async {
    final SessionBookInfo? info = audiobookSession.book;
    if (info == null) return;
    final MediaItem? item = await ReaderFushiSource.instance
        .mediaItemForBookKey(info.bookKey);
    if (item == null) return;
    // 源必须跟着 item 自己的 mediaSourceIdentifier 走（它已按当前 format 现算）：
    // 写死 ReaderFushiSource 会让漫画 / PDF 书用 EPUB 阅读器打开。
    await openMedia(
      ref: ref,
      mediaSource: item.getMediaSource(appModel: this),
      item: item,
    );
  }

  // ── search & dictionary display (delegated to PreferencesRepository) ─

  bool get autoSearchEnabled => prefsRepo.autoSearchEnabled;
  void toggleAutoSearchEnabled() => prefsRepo.toggleAutoSearchEnabled();

  // TODO-861②：是否扫描非日文文本（选区/查词）。默认 true，向后兼容。
  bool get scanNonJapaneseText => prefsRepo.scanNonJapaneseText;
  Future<void> setScanNonJapaneseText(bool value) =>
      prefsRepo.setScanNonJapaneseText(value);

  int get defaultSearchDebounceDelay => prefsRepo.defaultSearchDebounceDelay;
  int get searchDebounceDelay => prefsRepo.searchDebounceDelay;
  void setSearchDebounceDelay(int debounceDelay) =>
      prefsRepo.setSearchDebounceDelay(debounceDelay);

  double get defaultDictionaryFontSize => prefsRepo.defaultDictionaryFontSize;
  double get dictionaryFontSize => prefsRepo.dictionaryFontSize;
  void setDictionaryFontSize(double fontSize) =>
      prefsRepo.setDictionaryFontSize(fontSize);

  double get defaultPopupMaxWidth => prefsRepo.defaultPopupMaxWidth;
  double get popupMaxWidth => prefsRepo.popupMaxWidth;
  void setPopupMaxWidth(double width) => prefsRepo.setPopupMaxWidth(width);

  double get defaultPopupMaxHeight => prefsRepo.defaultPopupMaxHeight;
  double get popupMaxHeight => prefsRepo.popupMaxHeight;
  void setPopupMaxHeight(double height) => prefsRepo.setPopupMaxHeight(height);

  // 查词弹窗尺寸精细化（2026-07-13）：app 外覆盖窗 / 浏览器扩展的独立尺寸键。
  bool get overlayLookupIndependentSize =>
      prefsRepo.overlayLookupIndependentSize;
  Future<void> setOverlayLookupIndependentSize(bool value) =>
      prefsRepo.setOverlayLookupIndependentSize(value);
  double get overlayLookupMaxWidth => prefsRepo.overlayLookupMaxWidth;
  void setOverlayLookupMaxWidth(double width) =>
      prefsRepo.setOverlayLookupMaxWidth(width);
  double get overlayLookupMaxHeight => prefsRepo.overlayLookupMaxHeight;
  void setOverlayLookupMaxHeight(double height) =>
      prefsRepo.setOverlayLookupMaxHeight(height);

  bool get extensionPopupIndependentSize =>
      prefsRepo.extensionPopupIndependentSize;
  Future<void> setExtensionPopupIndependentSize(bool value) =>
      prefsRepo.setExtensionPopupIndependentSize(value);
  double get extensionPopupMaxWidth => prefsRepo.extensionPopupMaxWidth;
  void setExtensionPopupMaxWidth(double width) =>
      prefsRepo.setExtensionPopupMaxWidth(width);
  double get extensionPopupMaxHeight => prefsRepo.extensionPopupMaxHeight;
  void setExtensionPopupMaxHeight(double height) =>
      prefsRepo.setExtensionPopupMaxHeight(height);

  bool get galCardLookupIndependentSize =>
      prefsRepo.galCardLookupIndependentSize;
  Future<void> setGalCardLookupIndependentSize(bool value) =>
      prefsRepo.setGalCardLookupIndependentSize(value);
  double get galCardLookupMaxWidth => prefsRepo.galCardLookupMaxWidth;
  void setGalCardLookupMaxWidth(double width) =>
      prefsRepo.setGalCardLookupMaxWidth(width);
  double get galCardLookupMaxHeight => prefsRepo.galCardLookupMaxHeight;
  void setGalCardLookupMaxHeight(double height) =>
      prefsRepo.setGalCardLookupMaxHeight(height);

  /// 游戏内查词卡的「有效最大宽高」（跟随 app 内 / 解锁后独立）。
  /// 与 [overlayLookupEffectiveSize] 分开：卡片贴在游戏客户区里，合适尺寸与浮在整块
  /// 桌面上的覆盖窗本就不同，共用一个值必然一大一小。
  LookupSize get galCardLookupEffectiveSize => effectiveLookupSize(
    independent: galCardLookupIndependentSize,
    sceneWidth: galCardLookupMaxWidth,
    sceneHeight: galCardLookupMaxHeight,
    sharedWidth: popupMaxWidth,
    sharedHeight: popupMaxHeight,
  );

  /// app 外覆盖查词卡的「有效最大宽高」（跟随 app 内 / 解锁后独立）。
  /// controller 的窗口尺寸测算读它，而不是直接读 [popupMaxWidth]/[popupMaxHeight]。
  LookupSize get overlayLookupEffectiveSize => effectiveLookupSize(
    independent: overlayLookupIndependentSize,
    sceneWidth: overlayLookupMaxWidth,
    sceneHeight: overlayLookupMaxHeight,
    sharedWidth: popupMaxWidth,
    sharedHeight: popupMaxHeight,
  );

  /// 浏览器扩展弹窗的「有效最大宽高」（跟随 app 内 / 解锁后独立）。
  /// [browserExtensionThemeColors] 下发的 `--fushi-popup-max-*` 读它。
  LookupSize get extensionPopupEffectiveSize => effectiveLookupSize(
    independent: extensionPopupIndependentSize,
    sceneWidth: extensionPopupMaxWidth,
    sceneHeight: extensionPopupMaxHeight,
    sharedWidth: popupMaxWidth,
    sharedHeight: popupMaxHeight,
  );

  /// [extensionPopupEffectiveSize] 按给定偏好算（同 [popupDictionaryColumnsIn]）。
  static LookupSize extensionPopupEffectiveSizeIn(
    PreferencesRepository prefs,
  ) => effectiveLookupSize(
    independent: prefs.extensionPopupIndependentSize,
    sceneWidth: prefs.extensionPopupMaxWidth,
    sceneHeight: prefs.extensionPopupMaxHeight,
    sharedWidth: prefs.popupMaxWidth,
    sharedHeight: prefs.popupMaxHeight,
  );

  /// 弹窗尺寸精细化 Phase D：浏览器扩展弹窗被拖右下角把手调整尺寸后，content.js 经
  /// 扩展 ↔ app bridge（POST `/api/extension/popup-size`）回写最终基准最大宽高，由
  /// [FushiApiServer] 的 `onExtensionPopupSize` sink 调到这里。先 clamp 到与设置页两滑杆
  /// 同一 250-2000/200-1600（[resolveExtensionPopupSize]，任何异常/越界客户端都写不穿），
  /// 再按「拖即解锁」好品味写真值：一动手定制扩展尺寸就脱钩「跟随 app 内」——置
  /// [setExtensionPopupIndependentSize]`(true)` + 写 extension 宽/高键。滑杆与拖拽写同一真
  /// 值，下次查词 [extensionPopupEffectiveSize] 以新值下发（预期行为）。**只写扩展键**，
  /// 绝不碰 overlay / popupMax（app 内 / app 外覆盖窗各自的真值，串台即破坏它们）。
  void _applyExtensionPopupSize(double maxWidth, double maxHeight) {
    final LookupSize size = resolveExtensionPopupSize(
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    unawaited(setExtensionPopupIndependentSize(true));
    setExtensionPopupMaxWidth(size.width);
    setExtensionPopupMaxHeight(size.height);
  }

  bool get popupInstantScroll => prefsRepo.popupInstantScroll;
  Future<void> setPopupInstantScroll(bool value) =>
      prefsRepo.setPopupInstantScroll(value);

  // 瞬时滚动步长（占视口比例，clamp 0.1–1.0）：滚轮一格 / 手指滑满一步各一个旋钮。
  double get popupInstantScrollWheelStep =>
      prefsRepo.popupInstantScrollWheelStep;
  Future<void> setPopupInstantScrollWheelStep(double value) =>
      prefsRepo.setPopupInstantScrollWheelStep(value);
  double get popupInstantScrollTouchStep =>
      prefsRepo.popupInstantScrollTouchStep;
  Future<void> setPopupInstantScrollTouchStep(double value) =>
      prefsRepo.setPopupInstantScrollTouchStep(value);

  // BUG-1026：查词弹窗滚轮速度倍率（默认 1.0，clamp 0.5–5.0）。
  double get popupWheelSpeed => prefsRepo.popupWheelSpeed;
  Future<void> setPopupWheelSpeed(double value) =>
      prefsRepo.setPopupWheelSpeed(value);

  bool get popupBottomDocked => prefsRepo.popupBottomDocked;
  Future<void> setPopupBottomDocked(bool value) =>
      prefsRepo.setPopupBottomDocked(value);

  /// 底部停靠在 [module] 的媒体页里是否启用：每个模块一个独立开关，不受
  /// [popupBottomDocked] 门控（BUG-4713）。偏好仓库未装配时按默认值 OFF（跟随选区）。
  bool popupBottomDockedIn(ModuleId module) =>
      isPreferencesReady && prefsRepo.popupBottomDockedIn(module);
  Future<void> setPopupBottomDockedIn(ModuleId module, bool value) =>
      prefsRepo.setPopupBottomDockedIn(module, value);

  /// 查词弹窗宿主实际是否走底部停靠：宿主所属模块自己的开关。[module] 为 `null`
  /// （查词页 / 外部弹窗 / 悬浮歌词等不属于四个媒体模块的宿主）时听
  /// [popupBottomDocked]。弹窗宿主一律经它判定，不再直读 [popupBottomDocked]。
  bool popupBottomDockedFor(ModuleId? module) =>
      module == null ? popupBottomDocked : popupBottomDockedIn(module);

  bool get isFirstTimeSetup => prefsRepo.isFirstTimeSetup;
  void setFirstTimeSetupFlag() => prefsRepo.setFirstTimeSetupFlag();

  bool get onboardingCompleted => prefsRepo.onboardingCompleted;
  Future<void> setOnboardingCompleted({required bool value}) =>
      prefsRepo.setOnboardingCompleted(value: value);

  bool get onboardingFinished => prefsRepo.onboardingFinished;
  Future<void> setOnboardingFinished({required bool value}) =>
      prefsRepo.setOnboardingFinished(value: value);

  bool get onboardingHomeCardDismissed => prefsRepo.onboardingHomeCardDismissed;
  Future<void> setOnboardingHomeCardDismissed({required bool value}) =>
      prefsRepo.setOnboardingHomeCardDismissed(value: value);

  /// 「功能模块」用户意愿的读写。**平台判据不在这里**——见 [moduleVisibility]。
  ///
  /// 偏好仓库还没装配好时取出厂默认（[ModuleId.defaultEnabled]，fail-open）；复习
  /// 例外按关：此刻还不知道本安装是不是老用户（老用户升级后复习保持关、不提醒，见
  /// `PreferencesRepository.settleSrsMiningTargetInstallDefault`）。模块门控读得比 `initialise()`
  /// 早：设置 schema 的 `visible` 谓词同时喂渲染与搜索索引，展平索引这条路径在弹窗
  /// 词典入口与纯 widget 测试里都会撞上一个未初始化的 AppModel。裸 `prefsRepo!` 会
  /// 在那里抛 null check——而「读不到用户意愿」的安全方向是全都显示，不是把整个设置
  /// 页藏掉（与 module_registry 里「漏写映射默认恒在」同一个方向）。
  bool moduleEnabled(ModuleId module) => isPreferencesReady
      ? prefsRepo.moduleEnabled(module)
      : module != ModuleId.srs && module.defaultEnabled;

  Future<void> setModuleEnabled(ModuleId module, bool value) async {
    await prefsRepo.setModuleEnabled(module, value);
    // SRS 的「今天」与统计页共用日界 stats_day_reset_hour（设计铁律 G）。SRS 默认凌晨 4 点（与 Anki 一致），
    // 但它是默认关闭的模块：只在用户第一次打开 SRS、且从没自己设过日界时把它设为 4，
    // 不改动没开 SRS 的用户的统计口径（历史段不重分桶，只影响之后写入）。
    if (module == ModuleId.srs &&
        value &&
        prefsRepo.getPref(kStatDayResetHourPrefKey) == null) {
      await setStatDayResetHour(SrsDayContext.defaultRolloverHour);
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
      unawaited(ensureAnimeDownloadServiceRunning());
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

  /// 「功能模块」的用户排序（底栏 / 侧栏 tab 顺序，见 [ModuleVisibility.order]）。
  /// 偏好仓库没装配好时按枚举顺序，理由同 [moduleEnabled]。
  List<ModuleId> get moduleOrder =>
      isPreferencesReady ? prefsRepo.moduleOrder : const <ModuleId>[];

  /// 「设置」tab 在用户排序里的位置；null = 最后（见 [ModuleVisibility.settingsSlot]）。
  int? get moduleSettingsSlot =>
      isPreferencesReady ? prefsRepo.moduleSettingsSlot : null;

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
    prefOf: moduleEnabled,
    order: moduleOrder,
    settingsSlot: moduleSettingsSlot,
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

  /// 是否已展示过「上传/做种」首用提示（下载对话框首次推送时弹一次性提醒）。
  bool get torrentUploadIntroShown => prefsRepo.torrentUploadIntroShown;
  Future<void> setTorrentUploadIntroShown() =>
      prefsRepo.setTorrentUploadIntroShown();

  /// BT / 磁力下载前的 P2P 说明是否已勾「不再提示」（见 `p2p_download_notice.dart`）。
  bool get p2pDownloadNoticeDismissed => prefsRepo.p2pDownloadNoticeDismissed;
  Future<void> setP2pDownloadNoticeDismissed() =>
      prefsRepo.setP2pDownloadNoticeDismissed();

  /// 第三方游戏资源站下载前的风险说明是否已勾「不再提示」。
  bool get gameResourceNoticeDismissed => prefsRepo.gameResourceNoticeDismissed;
  Future<void> setGameResourceNoticeDismissed() =>
      prefsRepo.setGameResourceNoticeDismissed();

  /// 「下载」改名「浏览」的一次性搬迁提示是否已处理（见 `browse_moved_notice.dart`）。
  bool get browseMovedNoticeHandled => prefsRepo.browseMovedNoticeHandled;
  Future<void> setBrowseMovedNoticeHandled() =>
      prefsRepo.setBrowseMovedNoticeHandled();

  @override
  int get maximumTerms => prefsRepo.maximumTerms;
  void setMaximumTerms(int value) => prefsRepo.setMaximumTerms(value);

  /// 词典扫描窗口长度（码点，反馈 ezCjUoU2QM）；引擎经 [FushiDicts.scanLengthReader]
  /// 直接读同一个偏好，这里只给设置页用。
  int get lookupScanLength => prefsRepo.lookupScanLength;
  Future<void> setLookupScanLength(int value) =>
      prefsRepo.setLookupScanLength(value);

  void addToDictionaryHistory({required DictionarySearchResult result}) {
    MediaType mediaType = mediaTypes.values.toList()[currentHomeTabIndex];
    if (mediaType != DictionaryMediaType.instance) {
      ScrollController scrollController =
          DictionaryMediaType.instance.scrollController;
      if (scrollController.hasClients) {
        scrollController.jumpTo(0);
      }
    }

    dictRepo.addHistoryResult(result, maximumDictionaryHistoryItems);
  }

  /// Check if the database is still open.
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
  @override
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
  void addDatabaseCloseQuiescer(Future<void> Function() quiesce) {
    if (!_databaseCloseQuiescers.contains(quiesce)) {
      _databaseCloseQuiescers.add(quiesce);
    }
  }

  /// 撤销 [addDatabaseCloseQuiescer] 的登记。
  void removeDatabaseCloseQuiescer(Future<void> Function() quiesce) {
    _databaseCloseQuiescers.remove(quiesce);
  }

  /// Metadata operations queued in Dart have not necessarily reached Drift.
  /// Every DB close boundary must drain them, including partial-init retries.
  Future<void> _flushDictionaryWritesBeforeClose() async {
    if (_dictionaryRepoReady) await dictRepo.flushPendingWritesNow();
  }

  /// Safely shutdown and stop database operations.
  Future<void> shutdown() async {
    await closeDatabase();
    await platformServices.lifecycle.exitApp();
  }

  Future<void> closeForPopup() async {
    await _closeDatabaseSession();
    // 词典引擎实例是进程级的（不绑这一代连接）：弹窗进程随后结束，这里一并释放。
    FushiDicts.disposeInstance();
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
    if (_isInitialised) {
      // syncServerController 是 late final 带初始化器（读即构造）：仅在已 init（即已被
      // startIfEnabled 构造）时读它，避免「从未 init 却只为销毁而构造」。它既是常驻
      // 服务又是 ChangeNotifier，故 stop() 后还需 dispose()。
      // BUG-1573：dispose() 现在**自己**拆掉广播 / server / LAN 发现浏览器，并在
      // `_disposed` 后把 notifyListeners 变成 no-op —— 原来这两行的顺序（同步的
      // dispose 之后 stop 才恢复执行）必然让 stop 尾部的 notify 撞
      // 「dispose 后不得 notify」断言。stop 现在对并发调用幂等，这一行保留只是让
      // 关停在 dispose 之前就开始。
      unawaited(syncServerController.stop());
      syncServerController.dispose();
      unawaited(videoRemoteHost.dispose());
    }
    // 其余三个 stop 都 null 安全 / 单例安全，未启动也可调，无需 _isInitialised 守卫。
    unawaited(TexthookerWsClientManager.instance.stop());
    unawaited(stopFushiApiServer());
    // 查字幕按需建的那套 registry 不属于下载管线（管线关着时它才存在），得单独收。
    _disposeOnDemandSubtitleRegistry();
    unawaited(_musicPluginManager?.dispose());
    _musicPluginManager = null;
    _musicPluginRelay?.dispose();
    _musicPluginRelay = null;
    _trackingPluginManager?.changes.removeListener(_applyTrackingProviders);
    unawaited(_trackingPluginManager?.dispose());
    _trackingPluginManager = null;
    _trackingPluginProviders = null;
    final ExitFlushCallback? mihonExitShutdown = _mihonRuntimeExitShutdown;
    _mihonRuntimeExitShutdown = null;
    if (mihonExitShutdown != null) {
      ExitFlushRegistry.instance.unregister(mihonExitShutdown);
    }
    unawaited(_shutdownMihonRuntime());
    _mihonRuntime = null;
    if (_themeListenerAdded) {
      // [_themeListenerAdded] = themeNotifier 已赋值。订阅由 session 撤（removeListener 允许在 dispose 之后调用）；notifier 对象到此为止。
      themeNotifier.dispose();
    }
    dictionaryDownloadController.dispose();
    recommendedPackDownloadController.dispose();
    dictionaryEntriesNotifier.dispose();
    dictionarySearchAgainNotifier.dispose();
    dictionaryMenuNotifier.dispose();
    incognitoNotifier.dispose();
    databaseCloseNotifier.dispose();
    homeDictionaryTabRequest.dispose();
    mediaOpenNotifier.dispose();
    // session 的控制流订阅引用 audioCtrl 的 stream，须在 audioCtrl.dispose 前拆。
    audiobookSession.dispose();
    audioCtrl.dispose();
    gamepadService.dispose();
    // Dispose the extracted repository notifiers (all ChangeNotifiers). Only
    // when fully initialised — a failed/partial init leaves these `late`
    // fields unassigned, and reading them would throw.
    _prefsRepo?.dispose();
    if (_isInitialised) {
      mediaHistoryRepo.dispose();
    }
    // 弹窗进程挂的后台再探测（[_probeRemoteDictionaryHost]）随实例停掉。
    _remoteDictionaryReachability.dispose();
    _remoteDictionaryCatalogLifecycle?.dispose();
    _remoteDictionaryCatalogLifecycle = null;
    _remoteLookupHttpClient?.close();
    _remoteLookupHttpClient = null;
    // TODO-1961-a：退出前强制存一次 resume（下次启动据此续传/继续做种）。
    // 用最近一次 tick 缓存的计划 id 集合剪枝 —— dispose 是同步的，不能在这里
    // await 一次 `store.loadAll()`；缓存最多落后一个 tick（20s），代价只是某个
    // 刚删掉的计划多留一轮 resume 文件，下次启动的剪枝会立刻清掉它。
    _stopTorrentNetworkMonitor();
    _unregisterEmbeddedTorrentExitFlush();
    final Set<String>? keepIds = _animeDownloadPlanIds;
    // dispose 是同步的：关宿主（存 resume + 关 session + 退工作 isolate）只能
    // 投递出去。生产桌面退出不经这里（见 [_flushEmbeddedTorrentForExit]）。
    unawaited(
      _embeddedTorrentHostSlot.take().then(
        (EmbeddedTorrentHostClient? host) => host?.dispose(keepIds: keepIds),
      ),
    );
    torrentNetworkIssue.dispose();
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

  String get savedTags => prefsRepo.savedTags;
  void setSavedTags(String value) => prefsRepo.setSavedTags(value);

  bool get autoAddBookNameToTags => prefsRepo.autoAddBookNameToTags;
  void toggleAutoAddBookNameToTags() => prefsRepo.toggleAutoAddBookNameToTags();

  bool get autoAddCharPositionToTags => prefsRepo.autoAddCharPositionToTags;
  void toggleAutoAddCharPositionToTags() =>
      prefsRepo.toggleAutoAddCharPositionToTags();

  // TODO-1650 制卡图片/GIF 清晰度档 + 音频质量档（透传 prefsRepo）。默认档 = 旧压缩档
  // （现状零破坏）。制卡消费点用 [MiningMediaCompression.resolve] 据这两个档组装媒体档。
  int get miningImageQuality => prefsRepo.miningImageQuality;
  void setMiningImageQuality(int tier) => prefsRepo.setMiningImageQuality(tier);
  int get miningAudioQuality => prefsRepo.miningAudioQuality;
  void setMiningAudioQuality(int tier) => prefsRepo.setMiningAudioQuality(tier);

  // 互联「制卡到服务端」开关（透传 prefsRepo）。默认 false=本地制卡。
  // 用可空读 `_prefsRepo?`：`ankiRepositoryProvider` 在构建期即 watch 本 getter 决定是否
  // 包 RemoteMiningAnkiRepository，而 ankiViewModel/Repository 会被极早期或最小 harness
  // （texthooker/game 健康卡 BUG-1007、bare AppModel widget 测）读取——此时 prefsRepo 尚未
  // 装配（`prefsRepo`=`_prefsRepo!` 会抛 Null check）。prefs 未加载即「开关不可能开过」，
  // 语义正确落 false=本地制卡（现状），既复原「读 anki repo 无需完整初始化」的不变量，
  // 又避免早读崩溃。
  bool get mineToServerEnabled => _prefsRepo?.mineToServer ?? false;
  Future<void> setMineToServer(bool value) => prefsRepo.setMineToServer(value);

  /// 「制卡到已配对设备」每台主机的「保存到」（hostId → 目标；没有条目 = 主机默认，§4.8）。
  Map<String, RemoteMiningTarget> get mineToServerTargets =>
      _prefsRepo?.mineToServerTargets ?? const <String, RemoteMiningTarget>{};
  Map<String, String> get mineToServerTargetLabels =>
      _prefsRepo?.mineToServerTargetLabels ?? const <String, String>{};
  Future<void> setMineToServerTarget(
    String hostId,
    RemoteMiningTarget? target, {
    String? label,
  }) => prefsRepo.setMineToServerTarget(hostId, target, label: label);

  /// 主进程回到前台时重读查词弹窗（`:popup` 进程）会写的偏好行（BUG-4289，见
  /// [PreferencesRepository.popupWrittenKeys]）。偏好还没装配时什么都不做。
  Future<void> reloadPopupWrittenPrefs() async {
    final PreferencesRepository? prefs = _prefsRepo;
    if (prefs == null || _isDictionaryPopupProcess) return;
    if (await prefs.reloadPopupWrittenPrefs()) notifyListeners();
  }

  // 复习模块的「挖词目标」（透传 prefsRepo）。与 [mineToServerEnabled] 同理用可空读：
  // `ankiRepositoryProvider` 构建期就会读它。prefs 未装配时按 Anki（此刻不会有制卡，
  // 万一有，宁可照旧发 Anki）；装配后没设过取本安装的出厂默认（新装 srs / 老用户 anki）。
  SrsMiningTarget get srsMiningTarget => _prefsRepo == null
      ? SrsMiningTarget.anki
      : SrsMiningTarget.fromWire(_prefsRepo!.srsMiningTarget);
  Future<void> setSrsMiningTarget(SrsMiningTarget target) =>
      prefsRepo.setSrsMiningTarget(target.wire);

  /// 不叠本机作品会话的挖词目标（激活配置的值）：替别的设备 / 浏览器扩展 / 游戏串流接收端
  /// 制卡（`hostMiningAnkiRepositoryProvider`）用——主机此刻打开着哪本书与对端无关。
  SrsMiningTarget get hostSrsMiningTarget {
    final PreferencesRepository? prefs = _prefsRepo;
    if (prefs == null) return SrsMiningTarget.anki;
    return SrsMiningTarget.fromWire(
      prefs.withoutWorkScope(() => prefs.srsMiningTarget),
    );
  }

  // 挖词目标 = Fushi 复习时的「后台制卡」（透传 prefsRepo）。可空读同上：装饰链每次制卡
  // 现读它，prefs 未装配时按关（同步写入，现状）。
  bool get srsMiningBackground => _prefsRepo?.srsMiningBackground ?? false;
  Future<void> setSrsMiningBackground(bool value) =>
      prefsRepo.setSrsMiningBackground(value: value);

  // 旧首页可选面板显示档（只读，透传 prefsRepo）：首页小组件网格迁移首个布局时读
  // （[migrateHomeWidgetLayout]），不再写。可空读：prefs 未装配 = 全部 auto。
  Map<HomeDashboardPanel, HomeDashboardPanelMode> get homeDashboardPanelModes =>
      decodeHomeDashboardPanelModes(_prefsRepo?.homeDashboardPanels ?? '');

  // 首页小组件网格的两份布局（透传 prefsRepo）。可空读：prefs 未装配 = 都没编辑过。
  HomeWidgetLayout get homeWidgetLayout =>
      decodeHomeWidgetLayout(_prefsRepo?.homeWidgetLayout ?? '');
  Future<void> setHomeWidgetLayout(HomeWidgetLayout layout) =>
      prefsRepo.setHomeWidgetLayout(encodeHomeWidgetLayout(layout));

  // 复习卡片浏览器的保存视图（JSON，透传 prefsRepo）。可空读：prefs 未装配 = 没有。
  String get srsBrowseSavedViews => _prefsRepo?.srsBrowseSavedViews ?? '';
  Future<void> setSrsBrowseSavedViews(String json) =>
      prefsRepo.setSrsBrowseSavedViews(json);

  // 复习卡片浏览器表格选的列（透传 prefsRepo）。可空读：prefs 未装配 = 默认列。
  String get srsBrowseTableColumns => _prefsRepo?.srsBrowseTableColumns ?? '';
  Future<void> setSrsBrowseTableColumns(String columns) =>
      prefsRepo.setSrsBrowseTableColumns(columns);

  // 复习卡面外观（透传 prefsRepo）。可空读：prefs 未装配 = 模板默认外观。
  // 词频聚合不是卡面自己的设置，跟随查词的「词频聚合」叠上去（见
  // SrsCardAppearance.aggregateFrequency）。
  SrsCardAppearance get srsCardAppearance => SrsCardAppearance.decode(
    _prefsRepo?.srsCardAppearance ?? '',
  ).copyWith(aggregateFrequency: _prefsRepo?.harmonicFrequency ?? true);
  Future<void> setSrsCardAppearance(SrsCardAppearance appearance) =>
      prefsRepo.setSrsCardAppearance(appearance.encode());

  // 复习页顶栏悬浮（透传 prefsRepo）。可空读：prefs 未装配 = 悬浮（默认）。
  bool get srsReviewChromeFloating =>
      _prefsRepo?.srsReviewChromeFloating ?? true;
  Future<void> setSrsReviewChromeFloating(bool value) =>
      prefsRepo.setSrsReviewChromeFloating(value);

  // 复习页评分栏只留「重来 / 良好」（透传 prefsRepo）。可空读：prefs 未装配 = 四按钮。
  bool get srsReviewHideHardEasy => _prefsRepo?.srsReviewHideHardEasy ?? false;
  Future<void> setSrsReviewHideHardEasy(bool value) =>
      prefsRepo.setSrsReviewHideHardEasy(value);
  // 复习页布局（透传 prefsRepo）。可空读：prefs 未装配 = 无底部重播键、显示间隔。
  SrsReviewReplayButton get srsReviewReplayButton =>
      SrsReviewReplayButton.fromWire(_prefsRepo?.srsReviewReplayButton);
  Future<void> setSrsReviewReplayButton(SrsReviewReplayButton value) =>
      prefsRepo.setSrsReviewReplayButton(value.wire);
  // 复习页卡面手势映射（透传 prefsRepo）。可空读：prefs 未装配 / 值读不出 = 默认映射。
  SrsReviewGestureMap get srsReviewGestures =>
      SrsReviewGestureMap.decode(_prefsRepo?.srsReviewGestures ?? '');
  Future<void> setSrsReviewGestures(SrsReviewGestureMap value) =>
      prefsRepo.setSrsReviewGestures(value.encode());
  // 复习卡面图片大小（透传 prefsRepo）。可空读：prefs 未装配 = 原样。
  SrsReviewImageSize get srsReviewImageSize =>
      SrsReviewImageSize.fromWire(_prefsRepo?.srsReviewImageSize);
  Future<void> setSrsReviewImageSize(SrsReviewImageSize value) =>
      prefsRepo.setSrsReviewImageSize(value.wire);
  bool get srsReviewShowIntervals => _prefsRepo?.srsReviewShowIntervals ?? true;
  Future<void> setSrsReviewShowIntervals(bool value) =>
      prefsRepo.setSrsReviewShowIntervals(value);
  bool get srsReviewShowCounts => _prefsRepo?.srsReviewShowCounts ?? true;
  Future<void> setSrsReviewShowCounts(bool value) =>
      prefsRepo.setSrsReviewShowCounts(value);
  bool get srsReviewInlineEdit => _prefsRepo?.srsReviewInlineEdit ?? false;
  Future<void> setSrsReviewInlineEdit(bool value) =>
      prefsRepo.setSrsReviewInlineEdit(value);
  double get srsReviewVolume => _prefsRepo?.srsReviewVolume ?? 1.0;
  Future<void> setSrsReviewVolume(double value) =>
      prefsRepo.setSrsReviewVolume(value);
  double get srsReviewZoom => _prefsRepo?.srsReviewZoom ?? 1.0;

  /// 复习同步 v2 的文件夹存储位置（设备本地；透传 prefsRepo）。
  List<SrsFolderLocation> get srsFolderLocations =>
      _prefsRepo?.srsFolderLocations ?? const <SrsFolderLocation>[];
  Future<void> setSrsFolderLocations(List<SrsFolderLocation> value) =>
      prefsRepo.setSrsFolderLocations(value);

  /// 移除文件夹位置 [id]：配置里去掉、同一个事务里记进「内核待忘」清单（透传 prefsRepo，见
  /// [PreferencesRepository.removeSrsFolderLocation]）。
  Future<void> removeSrsFolderLocation(String id) =>
      prefsRepo.removeSrsFolderLocation(id);

  /// 移除了、复习内核还没忘掉的位置身份（同步调度器逐个 `location_forget`）。
  Set<String> get srsPendingLocationForgets =>
      _prefsRepo?.srsPendingLocationForgets ?? const <String>{};
  Future<void> markSrsLocationForgotten(String locationId) =>
      prefsRepo.markSrsLocationForgotten(locationId);

  /// 复习同步 v2 里这台设备关掉的通道位置（设备本地；透传 prefsRepo）。
  Set<String> get srsDisabledLocations =>
      _prefsRepo?.srsDisabledLocations ?? const <String>{};
  Future<void> setSrsLocationEnabled(String locationId, bool enabled) =>
      prefsRepo.setSrsLocationEnabled(locationId, enabled);

  /// 复习同步 v2 各存储位置的加密密钥（设备本地凭据；透传 prefsRepo）。
  Map<String, SrsLocationKey> get srsLocationKeys =>
      _prefsRepo?.srsLocationKeys ?? const <String, SrsLocationKey>{};
  Future<void> setSrsLocationKey(String locationId, SrsLocationKey? key) =>
      prefsRepo.setSrsLocationKey(locationId, key);

  /// 首次同步 v2 是否已确认（设备本地；prefs 未装配时按未确认，不同步）。
  bool get srsSync2MergeConfirmed =>
      _prefsRepo?.srsSync2MergeConfirmed ?? false;
  Future<void> setSrsSync2MergeConfirmed(bool value) =>
      prefsRepo.setSrsSync2MergeConfirmed(value);
  Future<void> setSrsReviewZoom(double value) =>
      prefsRepo.setSrsReviewZoom(value);

  // 挖词目标 = Fushi 复习时的落地位置（牌组 / 笔记类型 / 非内置类型的字段映射）。
  // 同样可空读：prefs 未装配 = 默认牌组 + Fushi 卡片。
  SrsMiningDestination get srsMiningDestination {
    final PreferencesRepository? prefs = _prefsRepo;
    if (prefs == null) return const SrsMiningDestination();
    return srsMiningDestinationIn(prefs);
  }

  /// 不叠本机作品会话的复习制卡落点（激活配置的值），与 [hostSrsMiningTarget] 同一用途。
  SrsMiningDestination get hostSrsMiningDestination {
    final PreferencesRepository? prefs = _prefsRepo;
    if (prefs == null) return const SrsMiningDestination();
    return prefs.withoutWorkScope(() => srsMiningDestinationIn(prefs));
  }

  Future<void> setSrsMiningDeckId(String id) =>
      prefsRepo.setSrsMiningDeckId(id);
  Future<void> setSrsMiningNoteTypeId(String id) =>
      prefsRepo.setSrsMiningNoteTypeId(id);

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

  // 视频制卡封面图片模式（片段 / GIF / 制卡时当前帧 / 字幕开头帧，透传 prefsRepo）。默认：全新安装 videoClip、存量升级 gif。
  VideoMiningImageMode get videoMiningImageMode =>
      prefsRepo.videoMiningImageMode;
  void setVideoMiningImageMode(VideoMiningImageMode mode) =>
      prefsRepo.setVideoMiningImageMode(mode);

  // 视频制卡句子音频来源（当前播放音轨 / 指定音轨 / 中置声道，透传 prefsRepo）。默认当前播放音轨。
  SentenceAudioSourcePick get videoMiningAudioSource =>
      prefsRepo.videoMiningAudioSource;
  Future<void> setVideoMiningAudioSource(SentenceAudioSourcePick pick) =>
      prefsRepo.setVideoMiningAudioSource(pick);

  // 在线视频制卡弹窗等不等（后台 / 看完再制卡 / 等待完成，透传 prefsRepo）。默认后台。
  VideoOnlineMiningMode get videoOnlineMiningMode =>
      prefsRepo.videoOnlineMiningMode;
  Future<void> setVideoOnlineMiningMode(VideoOnlineMiningMode mode) =>
      prefsRepo.setVideoOnlineMiningMode(mode);

  // 暂停时识别画面文字的范围（透传 prefsRepo）。默认所有视频。
  VideoPauseOcrScope get videoPauseOcrScope => prefsRepo.videoPauseOcrScope;
  Future<void> setVideoPauseOcrScope(VideoPauseOcrScope scope) =>
      prefsRepo.setVideoPauseOcrScope(scope);

  VideoMiningImageMode get galMiningImageMode => prefsRepo.galMiningImageMode;
  void setGalMiningImageMode(VideoMiningImageMode mode) =>
      prefsRepo.setGalMiningImageMode(mode);

  // 动图编码格式（AVIF / WebP / GIF，透传 prefsRepo）。默认 avif。与上面的「封面模式」
  // 正交：模式选用不用动图，格式选动图怎么编码。
  MiningAnimatedFormat get videoMiningAnimatedFormat =>
      prefsRepo.videoMiningAnimatedFormat;
  void setVideoMiningAnimatedFormat(MiningAnimatedFormat format) =>
      prefsRepo.setVideoMiningAnimatedFormat(format);

  MiningAnimatedFormat get galMiningAnimatedFormat =>
      prefsRepo.galMiningAnimatedFormat;

  /// 「高级制卡」卡片字段分区里显示的字段名（反馈 -K86qlwBg6）；null = 从没选过。
  List<String>? get advancedMiningVisibleFields =>
      prefsRepo.advancedMiningVisibleFields;
  Future<void> setAdvancedMiningVisibleFields(List<String> names) =>
      prefsRepo.setAdvancedMiningVisibleFields(names);

  /// 「高级制卡」对话框的分区布局（反馈 aZ99bm9R6K）。
  AdvancedMiningLayout get advancedMiningLayout =>
      prefsRepo.advancedMiningLayout;
  Future<void> setAdvancedMiningLayout(AdvancedMiningLayout layout) =>
      prefsRepo.setAdvancedMiningLayout(layout);

  /// 制卡动图只播放一次（反馈 ZxyIMK-C5V）。
  bool get miningAnimatedPlayOnce => prefsRepo.miningAnimatedPlayOnce;
  Future<void> setMiningAnimatedPlayOnce(bool value) =>
      prefsRepo.setMiningAnimatedPlayOnce(value);
  void setGalMiningAnimatedFormat(MiningAnimatedFormat format) =>
      prefsRepo.setGalMiningAnimatedFormat(format);

  // 静图（截图）编码格式（JPG / PNG，透传 prefsRepo）。默认 jpg=现状。与上面两轴正交：
  // 模式选用不用动图与取哪帧，本项只管那帧怎么编码。
  MiningStillFormat get videoMiningStillFormat =>
      prefsRepo.videoMiningStillFormat;
  void setVideoMiningStillFormat(MiningStillFormat format) =>
      prefsRepo.setVideoMiningStillFormat(format);

  MiningStillFormat get galMiningStillFormat => prefsRepo.galMiningStillFormat;
  void setGalMiningStillFormat(MiningStillFormat format) =>
      prefsRepo.setGalMiningStillFormat(format);

  // 音画同步片段格式（WebM VP9 / WebM AV1 / MP4，透传 prefsRepo）。默认由偏好层推导
  // （老 MP4 片段用户保持 MP4，其余平台默认）。仅封面模式为 videoClip 时生效。
  MiningClipFormat get videoMiningClipFormat => prefsRepo.videoMiningClipFormat;
  void setVideoMiningClipFormat(MiningClipFormat format) =>
      prefsRepo.setVideoMiningClipFormat(format);

  MiningClipFormat get galMiningClipFormat => prefsRepo.galMiningClipFormat;
  void setGalMiningClipFormat(MiningClipFormat format) =>
      prefsRepo.setGalMiningClipFormat(format);

  // galgame 制卡句子音频长度策略（反馈 II3jOBIhT5，透传 prefsRepo）。
  GalMiningAudioMode get galMiningAudioMode => prefsRepo.galMiningAudioMode;
  Future<void> setGalMiningAudioMode(GalMiningAudioMode mode) =>
      prefsRepo.setGalMiningAudioMode(mode);
  int get galMiningAudioSeconds => prefsRepo.galMiningAudioSeconds;
  Future<void> setGalMiningAudioSeconds(int seconds) =>
      prefsRepo.setGalMiningAudioSeconds(seconds);

  /// 单游戏 gal 制卡设置覆盖层（反馈 3dRZdakRdJ，透传 prefsRepo）。
  GalGameMiningOverrides galMiningOverrides(String gameId) =>
      prefsRepo.galMiningOverrides(gameId);
  Future<void> setGalMiningOverrides(
    String gameId,
    GalGameMiningOverrides overrides,
  ) => prefsRepo.setGalMiningOverrides(gameId, overrides);

  /// 全局 gal 制卡设置（设置页那一组）。
  GalMiningSettings get galMiningGlobalSettings => GalMiningSettings(
    imageMode: galMiningImageMode,
    animatedFormat: galMiningAnimatedFormat,
    stillFormat: galMiningStillFormat,
    clipFormat: galMiningClipFormat,
    audioLimit: GalMiningAudioLimit(
      mode: galMiningAudioMode,
      seconds: galMiningAudioSeconds,
    ),
  );

  /// 一次 gal 制卡实际生效的设置：全局 + [gameId]（`galgames.id`）的覆盖层。
  /// gameId 为空（不在库里的游戏 / 纯 WebSocket 文本源）时就是全局设置。
  ///
  /// 所有 gal 制卡入口都必须从这里取，传当前会话的
  /// `GalHookSessionController.activityGameKey`——各自读全局偏好会让「本游戏设置」
  /// 在漏改的入口上静默失效。
  GalMiningSettings galMiningSettingsForGame(String? gameId) {
    final GalMiningSettings global = galMiningGlobalSettings;
    if (gameId == null || gameId.isEmpty) return global;
    return GalMiningSettings.resolve(
      global: global,
      overrides: galMiningOverrides(gameId),
    );
  }

  /// 高级制卡句子音频起止微调步长（毫秒，反馈 3_VB7kAeHj），各宿主共用。
  int get advancedMiningAudioNudgeStepMs =>
      prefsRepo.advancedMiningAudioNudgeStepMs;
  void setAdvancedMiningAudioNudgeStepMs(int ms) =>
      unawaited(prefsRepo.setAdvancedMiningAudioNudgeStepMs(ms));

  /// 制卡句子音频头/尾 padding（毫秒），视频字幕与有声书两条制卡链共用。
  int get miningAudioHeadPadMs => prefsRepo.miningAudioHeadPadMs;
  void setMiningAudioHeadPadMs(int ms) => prefsRepo.setMiningAudioHeadPadMs(ms);
  int get miningAudioTailPadMs => prefsRepo.miningAudioTailPadMs;
  void setMiningAudioTailPadMs(int ms) => prefsRepo.setMiningAudioTailPadMs(ms);

  /// 有声书倍速制卡：句子音频跟随播放倍速（默认开）。
  bool get miningAudioFollowPlaybackSpeed =>
      prefsRepo.miningAudioFollowPlaybackSpeed;
  void toggleMiningAudioFollowPlaybackSpeed() =>
      prefsRepo.toggleMiningAudioFollowPlaybackSpeed();

  /// 制卡句子音频跟随播放音量（默认开，d7mXlstcv9）。
  bool get miningAudioFollowPlaybackVolume =>
      prefsRepo.miningAudioFollowPlaybackVolume;
  void toggleMiningAudioFollowPlaybackVolume() =>
      prefsRepo.toggleMiningAudioFollowPlaybackVolume();

  bool get deduplicatePitchAccents => prefsRepo.deduplicatePitchAccents;
  void toggleDeduplicatePitchAccents() =>
      prefsRepo.toggleDeduplicatePitchAccents();

  bool get harmonicFrequency => prefsRepo.harmonicFrequency;
  void toggleHarmonicFrequency() => prefsRepo.toggleHarmonicFrequency();

  bool get showExpressionTags => prefsRepo.showExpressionTags;
  void toggleShowExpressionTags() => prefsRepo.toggleShowExpressionTags();

  bool get collapseDictionaries => prefsRepo.collapseDictionaries;
  void toggleCollapseDictionaries() => prefsRepo.toggleCollapseDictionaries();
  bool get compactGlossaries => prefsRepo.compactGlossaries;

  /// 制卡提示开关（设置 → 制卡 → 制卡提示，反馈 zNuGKLIhmT / aK5wv0CnWf）。
  bool get mineNoticeSuccess => prefsRepo.mineNoticeSuccess;
  Future<void> setMineNoticeSuccess(bool value) =>
      prefsRepo.setMineNoticeSuccess(value);
  bool get mineNoticeDuplicate => prefsRepo.mineNoticeDuplicate;
  Future<void> setMineNoticeDuplicate(bool value) =>
      prefsRepo.setMineNoticeDuplicate(value);

  /// [FushiToast.mineNoticeFilter] 的接线：偏好还没载入（启动最早期）时一律弹。
  bool mineNoticeShown(MineToastStatus status) =>
      _prefsRepo?.mineNoticeShown(status) ?? true;
  void toggleCompactGlossaries() => prefsRepo.toggleCompactGlossaries();
  bool get dictionaryUnifiedStyle => prefsRepo.dictionaryUnifiedStyle;
  void toggleDictionaryUnifiedStyle() =>
      prefsRepo.toggleDictionaryUnifiedStyle();

  /// TODO-1357: 查词弹窗「列数 / 自动展开词典数」的平台三态默认解析（纯函数，供守卫）。
  /// - 用户显式设过（[hasExplicit]）→ 一律遵从其存储值 [stored]（尊重用户）。
  /// - 从未设过：桌面（pointer:fine，[isDesktop]）→ [desktopDefault]；
  ///   移动端窄屏 → [mobileDefault]（不硬塞多列 / 多词典，避免窄屏挤爆）。
  /// [desktopDefault] / [mobileDefault] 让列数与自动展开数各定各的平台默认（列数封顶更
  /// 宽松、由 popup.js 视口收敛兜底；自动展开数保守）。
  static int resolvePopupDesktopDefault({
    required bool hasExplicit,
    required int stored,
    required bool isDesktop,
    int desktopDefault = 2,
    int mobileDefault = 1,
  }) => hasExplicit ? stored : (isDesktop ? desktopDefault : mobileDefault);

  /// TODO-1357: 查词弹窗默认「最多列数」（桌面 / 移动均未设 3 / 显式遵从）。列数是
  /// 「自动填充、封顶用户值」——真实生效列数由 popup.js 的视口收敛（每列 ≥170px）算出，
  /// 故默认统一放宽到 3（宽屏 / 宽屏手机铺满、窄屏自动收回，不再硬塞挤爆）。所有
  /// `--dict-columns` 注入点（app_model / dictionary_popup_webview /
  /// popup_settings_injection）都读本 getter，平台默认在此单点收口。
  int get popupDictionaryColumns => popupDictionaryColumnsIn(prefsRepo);

  /// [popupDictionaryColumns] 按给定偏好算（浏览器扩展所选配置的只读视图用）。
  int popupDictionaryColumnsIn(PreferencesRepository prefs) =>
      resolvePopupDesktopDefault(
        hasExplicit: prefs.hasExplicitPopupDictionaryColumns,
        stored: prefs.popupDictionaryColumns,
        isDesktop: isDesktopPlatform,
        desktopDefault: 3,
        mobileDefault: 3,
      );
  Future<void> setPopupDictionaryColumns(int columns) =>
      prefsRepo.setPopupDictionaryColumns(columns);

  /// 自动展开默认「第一行铺满即展开」（用户拍板 2026-07-14）：未显式设过时默认 1 **行**，
  /// popup.js 再乘当前有效列数（`autoExpandCount` = rows × cols），所以展开本数天然
  /// 跟随列数——列数 3 就是第一行那 3 本，列数改了默认也跟着改，正是拍板的语义。
  ///
  /// BUG-1271：本默认值原本返回 [popupDictionaryColumns]。拍板当时这个偏好的单位是
  /// 「本数」，返回列数 = 「第一行铺满」是对的；TODO-845 之后把单位改成了「行数」，
  /// 却没换算这个默认值，于是它变成 cols **行** × cols 列 = cols² 本 —— 出厂默认
  /// （列数 3）从意图的 3 本膨胀成 9 本，列数调到 4 就是 16 本。单位是行，「第一行
  /// 铺满」就只能写 1。
  ///
  /// 用户显式设过一律遵从其存储值（存量显式值仍按旧「本数」语义写入，会被当成行数
  /// 读，见 BUG-1271 备注；滑块可见可自调，故不做静默数据迁移）。
  int get popupAutoExpandDictionaries =>
      prefsRepo.hasExplicitPopupAutoExpandDictionaries
      ? prefsRepo.popupAutoExpandDictionaries
      : 1;
  Future<void> setPopupAutoExpandDictionaries(int count) =>
      prefsRepo.setPopupAutoExpandDictionaries(count);

  // TODO-1046: daily/weekly reading goals (characters). 0 = unset/off; the
  // statistics page hides the goal card. Delegated to prefsRepo.
  int get readingGoalDailyChars => prefsRepo.readingGoalDailyChars;
  Future<void> setReadingGoalDailyChars(int value) =>
      prefsRepo.setReadingGoalDailyChars(value);
  int get readingGoalWeeklyChars => prefsRepo.readingGoalWeeklyChars;
  Future<void> setReadingGoalWeeklyChars(int value) =>
      prefsRepo.setReadingGoalWeeklyChars(value);

  /// 字数目标周期（日 / 周二选一，反馈 CjIr9RGSCe）。
  StudyGoalPeriod get readingGoalPeriod => prefsRepo.readingGoalPeriod;
  Future<void> setReadingGoalPeriod(StudyGoalPeriod value) =>
      prefsRepo.setReadingGoalPeriod(value);

  /// 文字目标单位（全局）。
  @override
  StudyGoalUnitChoice get readingGoalTextUnit => prefsRepo.readingGoalTextUnit;
  Future<void> setReadingGoalTextUnit(StudyGoalUnitChoice value) =>
      prefsRepo.setReadingGoalTextUnit(value);

  /// 学习目标记录（没编辑过时由旧偏好现算，见 [PreferencesRepository.studyGoals]）。
  @override
  List<StudyGoal> get studyGoals => prefsRepo.studyGoals;
  Future<void> setStudyGoals(List<StudyGoal> goals) =>
      prefsRepo.setStudyGoals(goals);

  /// 追加一条目标（列表末尾）。
  @override
  Future<void> addStudyGoal(StudyGoal goal) =>
      setStudyGoals(<StudyGoal>[...studyGoals, goal]);

  /// 按 id 整条替换；id 不在列表里时什么都不做。
  @override
  Future<void> updateStudyGoal(StudyGoal goal) async {
    final List<StudyGoal> goals = studyGoals;
    final int index = goals.indexWhere((StudyGoal g) => g.id == goal.id);
    if (index < 0) return;
    await setStudyGoals(<StudyGoal>[...goals]..[index] = goal);
  }

  /// 按 id 删除。
  @override
  Future<void> removeStudyGoal(String id) => setStudyGoals(<StudyGoal>[
    for (final StudyGoal g in studyGoals)
      if (g.id != id) g,
  ]);

  /// 把 [goal] 放回第 [index] 位（删除后「撤销」：回到原来的位置）。id 已在列表里时
  /// 什么都不做；[index] 超出范围时夹到末尾。
  @override
  Future<void> insertStudyGoal(StudyGoal goal, int index) async {
    final List<StudyGoal> goals = studyGoals;
    if (goals.any((StudyGoal g) => g.id == goal.id)) return;
    await setStudyGoals(
      <StudyGoal>[...goals]..insert(index.clamp(0, goals.length), goal),
    );
  }

  /// 按 [ids] 的先后重排目标记录（设置 › 目标的组内拖动 / 上移下移）。顺序只有记录
  /// 列表这一份真值：[ids] 里没有的记录按原先后排在末尾，不认识的 id 忽略，记录本身
  /// 一条不增不减；顺序没变时不写偏好。
  Future<void> reorderStudyGoals(List<String> ids) async {
    final List<StudyGoal> goals = studyGoals;
    final Map<String, StudyGoal> byId = <String, StudyGoal>{
      for (final StudyGoal g in goals) g.id: g,
    };
    final List<StudyGoal> next = <StudyGoal>[
      for (final String id in ids.toSet())
        if (byId[id] case final StudyGoal g) g,
    ];
    final Set<String> placed = <String>{for (final StudyGoal g in next) g.id};
    next.addAll(goals.where((StudyGoal g) => !placed.contains(g.id)));
    bool same = true;
    for (int i = 0; i < goals.length; i++) {
      if (goals[i].id != next[i].id) {
        same = false;
        break;
      }
    }
    if (same) return;
    await setStudyGoals(next);
  }

  /// 复习目标为什么在首页上不出现（与 `srsMiningToReviewProvider` 同一判据：复习模块
  /// 开着、挖词目标是 Fushi 复习时才有复习数）。
  @override
  StudyGoalReviewsHidden? get studyGoalReviewsHidden =>
      studyGoalReviewsHiddenFor(
        srsModuleEnabled: moduleVisibility.isEnabled(ModuleId.srs),
        miningToAnki: srsMiningTarget != SrsMiningTarget.srs,
      );

  /// 首页「今日」格主目标（记录 id）与左右滑范围。
  String get homeTodayMainGoal => prefsRepo.homeTodayMainGoal;
  Future<void> setHomeTodayMainGoal(String goalId) =>
      prefsRepo.setHomeTodayMainGoal(goalId);
  String get homeTodayPageGoal => prefsRepo.homeTodayPageGoal;
  Future<void> setHomeTodayPageGoal(String goalId) =>
      prefsRepo.setHomeTodayPageGoal(goalId);
  StudyGoalSwipeScope get homeTodaySwipeGoals => prefsRepo.homeTodaySwipeGoals;
  Future<void> setHomeTodaySwipeGoals(StudyGoalSwipeScope value) =>
      prefsRepo.setHomeTodaySwipeGoals(value);
  StudyGoalTodayLayout get homeTodayLayout => prefsRepo.homeTodayLayout;
  Future<void> setHomeTodayLayout(StudyGoalTodayLayout value) =>
      prefsRepo.setHomeTodayLayout(value);

  /// 当前周期下生效的字数目标（0 = 未设）。
  int get readingGoalActiveChars => prefsRepo.readingGoalActiveChars;

  // 桌面小组件「目标」卡的其余每日目标（0 = 关，随 Profile）。
  int get studyGoalDailyMinutes => prefsRepo.studyGoalDailyMinutes;
  Future<void> setStudyGoalDailyMinutes(int value) =>
      prefsRepo.setStudyGoalDailyMinutes(value);
  int get studyGoalDailyReadingMinutes =>
      prefsRepo.studyGoalDailyReadingMinutes;
  Future<void> setStudyGoalDailyReadingMinutes(int value) =>
      prefsRepo.setStudyGoalDailyReadingMinutes(value);
  int get studyGoalDailyListeningMinutes =>
      prefsRepo.studyGoalDailyListeningMinutes;
  Future<void> setStudyGoalDailyListeningMinutes(int value) =>
      prefsRepo.setStudyGoalDailyListeningMinutes(value);
  int get studyGoalDailyVideoMinutes => prefsRepo.studyGoalDailyVideoMinutes;
  Future<void> setStudyGoalDailyVideoMinutes(int value) =>
      prefsRepo.setStudyGoalDailyVideoMinutes(value);
  int get srsGoalDailyReviews => prefsRepo.srsGoalDailyReviews;
  Future<void> setSrsGoalDailyReviews(int value) =>
      prefsRepo.setSrsGoalDailyReviews(value);
  int get miningGoalDailyCards => prefsRepo.miningGoalDailyCards;
  Future<void> setMiningGoalDailyCards(int value) =>
      prefsRepo.setMiningGoalDailyCards(value);

  // Android 桌面小组件的默认隐私（设备本地）。
  bool get widgetPrivacyHideTitles => prefsRepo.widgetPrivacyHideTitles;
  Future<void> setWidgetPrivacyHideTitles(bool value) =>
      prefsRepo.setWidgetPrivacyHideTitles(value);
  bool get widgetPrivacyHideDefinitions =>
      prefsRepo.widgetPrivacyHideDefinitions;
  Future<void> setWidgetPrivacyHideDefinitions(bool value) =>
      prefsRepo.setWidgetPrivacyHideDefinitions(value);
  bool get widgetPrivacyHideProfile => prefsRepo.widgetPrivacyHideProfile;
  Future<void> setWidgetPrivacyHideProfile(bool value) =>
      prefsRepo.setWidgetPrivacyHideProfile(value);

  /// v92 阅读空闲门（分钟 / Duration 两种形态；阅读器建 StudyClock 时取后者）。
  /// 偏好层未就绪（精简初始化路径 / 测试 harness）时回落默认 10 分钟——阅读器
  /// 建时钟绝不能因为一个可选偏好没加载而整页崩掉。
  int get readingIdleTimeoutMinutes =>
      _prefsRepo?.readingIdleTimeoutMinutes ??
      kDefaultReadingIdleTimeout.inMinutes;
  Duration get readingIdleTimeout =>
      Duration(minutes: readingIdleTimeoutMinutes);
  Future<void> setReadingIdleTimeoutMinutes(int value) =>
      prefsRepo.setReadingIdleTimeoutMinutes(value);

  /// 小说阅读器阅读计时的开始方式。偏好层未就绪（精简初始化 / 测试 harness）时
  /// 回落默认「打开即开始」，与改造前行为一致。
  ReaderStudyClockStartMode get readerStudyClockStartMode =>
      _prefsRepo?.readerStudyClockStartMode ??
      kDefaultReaderStudyClockStartMode;
  Future<void> setReaderStudyClockStartMode(ReaderStudyClockStartMode mode) =>
      prefsRepo.setReaderStudyClockStartMode(mode);

  /// 统计「今日」重置时刻（整点）。偏好层未就绪时回落 0（本地午夜）。
  int get statDayResetHour => _prefsRepo?.statDayResetHour ?? 0;
  Future<void> setStatDayResetHour(int value) async {
    await prefsRepo.setStatDayResetHour(value);
    _applyStatDayResetHour();
  }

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
    await setStatDayResetHour(value);
    final int hour = statDayResetHour;
    final String uid = await database.resolveActiveProfileUid();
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
    } catch (e, stack) {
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
    } catch (e, stack) {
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
    if (profileUid != await database.resolveActiveProfileUid()) return;
    final Object? pending = prefsRepo.getPref(
      _srsDayRolloverPendingKey(profileUid),
    );
    if (pending is int && pending >= 0) return;
    final SrsDayRollover? synced = await readSynced();
    if (synced == null) return;
    final String seenKey = _srsDayRolloverSeenKey(profileUid);
    if (prefsRepo.getPref(seenKey) == synced.editId) return;
    await prefsRepo.setPref(seenKey, synced.editId);
    if (synced.hour != statDayResetHour) {
      await setStatDayResetHour(synced.hour);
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

  /// 把偏好镜像到 [FushiDatabase.statDayResetHour]——dateKey 派生的唯一输入——与
  /// [StatWindow.weekStartDay]（一周从星期几开始，「本周」窗口的唯一输入）。偏好
  /// 加载后（主进程 / 弹窗进程两条初始化路径）、偏好缓存整体重载后
  /// （[refreshPrefCache]：切 Profile、别的进程改过偏好）与用户改设置时各调一次。
  void _applyStatDayResetHour() {
    FushiDatabase.statDayResetHour = statDayResetHour;
    StatWindow.weekStartDay = statWeekStart;
  }

  /// 一周从星期几开始（[DateTime.weekday]，缺省周一）。偏好层未就绪时回落周一。
  int get statWeekStart => _prefsRepo?.statWeekStart ?? DateTime.monday;
  Future<void> setStatWeekStart(int day) async {
    await prefsRepo.setStatWeekStart(day);
    _applyStatDayResetHour();
  }

  /// 远端词典查词的总闸：**派生值**，至少一台已配对 host 开着「用这台服务器查词典」
  /// （[DictionaryRepository.remoteLookupHostIds]，即 [remoteDictionaryLookupHostIdsOf]
  /// 口径）才为 true。用户拍板（2026-11-09）删掉了与每台 host 开关重复的全局开关；
  /// 存量偏好 `remote_lookup_enabled` 只剩一次性迁移读它
  /// （[PreferencesRepository.settleRemoteLookupHostSwitches]），没有任何 UI 再写它。
  bool get remoteLookupEnabled =>
      _dictionaryRepoReady && dictRepo.remoteLookupHostIds.isNotEmpty;

  /// 配对列表的内存副本（主进程跟随 [SyncRepository.fushiClientUrlsRevision]），只给
  /// 设置页「查词 › 词典服务器」那行的同步副标题用（[remoteDictionaryServersSummary]）。
  /// 查词闸门不读它（弹窗进程没有这条广播），读 [remoteLookupEnabled]。
  List<FushiClientUrl> get pairedFushiClientUrls => _pairedFushiClientUrls;
  List<FushiClientUrl> _pairedFushiClientUrls = const <FushiClientUrl>[];

  /// 重读 [pairedFushiClientUrls]。读失败只记日志、保留旧副本（只是一行副标题）。
  Future<void> refreshPairedFushiClientUrls() async {
    if (!isDatabaseReady) return;
    try {
      _pairedFushiClientUrls = List<FushiClientUrl>.unmodifiable(
        await SyncRepository(_database).getFushiClientUrls(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('AppModel.pairedFushiClientUrls', e, stack);
    }
  }

  void _onPairedFushiClientUrlsChanged() =>
      unawaited(refreshPairedFushiClientUrls());

  bool get fushiApiServerEnabled => prefsRepo.fushiApiServerEnabled;
  Future<void> setFushiApiServerEnabled(bool value) =>
      prefsRepo.setFushiApiServerEnabled(value);

  int get fushiApiPort => prefsRepo.fushiApiPort;
  Future<void> setFushiApiPort(int value) => prefsRepo.setFushiApiPort(value);

  String get fushiApiKey => prefsRepo.fushiApiKey;
  Future<void> setFushiApiKey(String value) => prefsRepo.setFushiApiKey(value);

  FushiApiAccessMode get fushiApiAccessMode =>
      FushiApiAccessMode.fromWireName(prefsRepo.fushiApiAccessMode);
  Future<void> setFushiApiAccessMode(FushiApiAccessMode value) =>
      prefsRepo.setFushiApiAccessMode(value.wireName);

  String get fushiApiAllowedNetworks => prefsRepo.fushiApiAllowedNetworks;
  Future<void> setFushiApiAllowedNetworks(String value) =>
      prefsRepo.setFushiApiAllowedNetworks(value);

  /// 由偏好拼出的网络层访问策略。白名单写入前已在设置里校验过，这里遇到非法条目
  /// （手改偏好 / 旧数据）只丢弃该条——丢弃只会收紧放行范围，不会放宽。
  FushiApiAccessPolicy get fushiApiAccessPolicy => FushiApiAccessPolicy(
    mode: fushiApiAccessMode,
    allowedNetworks: parseFushiIpNetworks(fushiApiAllowedNetworks).networks,
  );

  /// 端口 / 密钥 / 访问范围变更后的统一收尾：服务开着就按新配置重启，并把新的
  /// host/port/token 写进本机已解压的浏览器扩展副本（扩展靠它自动配置；此前只在
  /// 扩展内容指纹变化时才重写，改密钥后扩展永远拿着旧 token → 「API 密钥不匹配」）。
  ///
  /// 端口被占时抛 [SyncServerPortInUseException]（此时开关已被复位为 false）。
  Future<void> applyFushiApiServerConfigChange() async {
    try {
      if (fushiApiServerEnabled) {
        await stopFushiApiServer();
        await startFushiApiServer();
      }
    } finally {
      await syncBrowserExtensionServerConfig();
    }
  }

  /// 改端口：新端口被占时**回滚到旧端口**并在旧端口上重新拉起服务，返回 false；
  /// 成功返回 true。服务关着时只落偏好。
  Future<bool> changeFushiApiPort(int port) async {
    final int previous = fushiApiPort;
    if (port == previous) return true;
    final bool wasEnabled = fushiApiServerEnabled;
    await setFushiApiPort(port);
    try {
      await applyFushiApiServerConfigChange();
      return true;
    } on SyncServerPortInUseException {
      await setFushiApiPort(previous);
      if (wasEnabled) await setFushiApiServerEnabled(true);
      try {
        await applyFushiApiServerConfigChange();
      } on SyncServerPortInUseException catch (e) {
        // 旧端口在这期间也被别的进程占了：start 已把开关复位为 false，服务如实
        // 停着；端口仍回滚到旧值，结果同样是「没改成」。
        debugPrint('Fushi API rollback to port $previous failed: $e');
      }
      return false;
    }
  }

  /// 把当前 server 真值写进本机已解压的浏览器扩展副本（没装过不落盘）。
  Future<void> syncBrowserExtensionServerConfig() async {
    if (!browserExtensionInstallAvailableOn(defaultTargetPlatform)) return;
    if (!moduleVisibility.isEnabled(ModuleId.web)) return;
    await rewriteBrowserExtensionServerConfig(
      BrowserExtensionServerConfig(
        host: '127.0.0.1',
        port: fushiApiPort,
        token: fushiApiKey,
      ),
    );
  }

  /// [fushiApiKey] 为空时播种一枚随机 key（与 sync server 同款密码学安全随机源），
  /// 返回是否真的播种了。**绝不覆盖**非空值：主 Fushi API 一旦有 key，本机回环请求
  /// 也必须带 key，覆盖会让已配好的客户端（Yomitan / 浏览器扩展 / 另一台设备）401。
  Future<bool> seedFushiApiKeyIfEmpty() async {
    if (fushiApiKey.isNotEmpty) return false;
    await setFushiApiKey(FushiSyncServer.generateToken());
    return true;
  }

  /// 用户在设置里拨动「Fushi API 服务器」开关。与 [setFushiApiServerEnabled] 的区别：
  /// **从关到开**那一刻若 key 为空就先播种一枚（复习模块的 AnkiConnect 兼容端点没
  /// key 时只收回环请求，别的设备连它必须带 key）。已开着 + 空 key 的存量用户不走
  /// 这里（启动只读偏好），他们不带 key 的本机客户端不会突然 401。
  Future<void> setFushiApiServerEnabledByUser(bool value) async {
    if (value && !fushiApiServerEnabled) {
      await seedFushiApiKeyIfEmpty();
    }
    await setFushiApiServerEnabled(value);
  }

  /// 实验性：整套键盘/手柄焦点导航是否启用（默认 false）。关闭时 main.dart 不安装
  /// FushiFocusRoot/Ring，App 回退到 Flutter 原生焦点遍历。
  bool get experimentalFocusNavigationEnabled =>
      prefsRepo.experimentalFocusNavigationEnabled;
  Future<void> setExperimentalFocusNavigationEnabled(bool value) =>
      prefsRepo.setExperimentalFocusNavigationEnabled(value);

  bool get texthookerEnabled => prefsRepo.texthookerEnabled;
  Future<void> setTexthookerEnabled(bool value) =>
      prefsRepo.setTexthookerEnabled(value);

  List<String> get texthookerUrls => prefsRepo.texthookerUrls;
  Future<void> setTexthookerUrls(List<String> urls) =>
      prefsRepo.setTexthookerUrls(urls);

  /// galgame 游戏库仓储（v55 起真相源是 Drift 表 `galgames`，不再是偏好 JSON）。
  ///
  /// 懒建：绑的是 [database]，只有真正用到游戏库的路径才会碰它，冷启动不多跑查询。
  /// 库页/详情页直接用这个仓储做增删改与会话查询。
  ///
  /// 仓储绑的是这一代连接：本代关闭时丢掉，下一代懒建新的。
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

  /// 游戏库页的排序/筛选视图偏好（JSON 串，空 = 默认视图）。
  String get galgameLibraryView => prefsRepo.galgameLibraryView;
  Future<void> setGalgameLibraryView(String encoded) =>
      prefsRepo.setGalgameLibraryView(encoded);

  // TODO-1030 M0 — 全局查词是否抓取选中文本上下文（隐私敏感，默认关）。
  bool get globalContextCaptureEnabled => prefsRepo.globalContextCaptureEnabled;
  Future<void> setGlobalContextCaptureEnabled(bool v) =>
      prefsRepo.setGlobalContextCaptureEnabled(v);

  /// 防截屏（桌面查词浮窗，Windows）。存储键沿用历史名 `clipboard_panel_block_capture`。
  bool get lookupBlockCapture => prefsRepo.lookupBlockCapture;
  Future<void> setLookupBlockCapture(bool v) =>
      prefsRepo.setLookupBlockCapture(v);

  /// 应用外快捷键总开关（见 [PreferencesRepository.appExternalHotkeysEnabled]）。
  bool get appExternalHotkeysEnabled => prefsRepo.appExternalHotkeysEnabled;
  Future<void> setAppExternalHotkeysEnabled(bool v) =>
      prefsRepo.setAppExternalHotkeysEnabled(v);

  Map<String, String> get customDictCSS => prefsRepo.customDictCSS;
  String getCustomCSSForDict(String dictName) =>
      prefsRepo.getCustomCSSForDict(dictName);
  Future<void> setCustomCSSForDict(String dictName, String css) =>
      prefsRepo.setCustomCSSForDict(dictName, css);

  String get globalDictCSS => prefsRepo.globalDictCSS;
  Future<void> setGlobalDictCSS(String css) => prefsRepo.setGlobalDictCSS(css);

  // ── 可视化样式规则 ───────────────────────────────────────────────────
  //
  // 上面两个 getter 是**用户手写的原文**，编辑器要拿它回填文本框，绝不能混进
  // 编译产物。下面的 effective* 才是注入弹窗的最终值（产物在前、手写在后）。

  /// 可视化样式规则表（真相源：偏好 [dictStyleRulesPrefKey]）。
  ///
  /// 偏好没就绪时返回空表而不是崩：弹窗注入链（`buildPopupStaticSettingsJs`）会
  /// 在偏好未初始化的裸 AppModel 上被 widget 测试调到，而「还没有偏好」的正确
  /// 语义就是「一条规则都没设」。
  List<DictStyleRule> get dictStyleRules {
    if (!isPreferencesReady) return const <DictStyleRule>[];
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
    final String authored = globalDictCSS;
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
    final Map<String, String> authored = customDictCSS;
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
    final Map<String, String> css = _compileCustomDictCss(rules, authored);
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

  /// 单典 CSS 的编译本身（可视化产物 + 手写，逐本合并）：[effectiveCustomDictCSS] 与
  /// 浏览器扩展所选配置的视图（[browserExtensionPopupDictionaryCssForView]）共用。
  static Map<String, String> _compileCustomDictCss(
    List<DictStyleRule> rules,
    Map<String, String> authored,
  ) {
    final Set<String> names = <String>{
      ...authored.keys,
      ...dictionariesWithStyleRules(rules),
    };
    final Map<String, String> out = <String, String>{};
    for (final String name in names) {
      final String merged = mergeGeneratedAndAuthoredCss(
        buildPerDictionaryStyleCss(rules, name),
        authored[name] ?? '',
      );
      if (merged.trim().isEmpty) continue;
      out[name] = merged;
    }
    return Map<String, String>.unmodifiable(out);
  }

  // ── audio sources (delegated) ────────────────────────────────────────

  /// Anki 本地音频服务器（5050）内置预设 URL 的镜像，供 UI（重置默认）引用。
  static const String ankiLocalAudioUrl =
      PreferencesRepository.ankiLocalAudioUrl;

  List<String> get audioSources => prefsRepo.audioSources;

  List<AudioSourceConfig> get audioSourceConfigs =>
      audioSourceConfigsFrom(prefsRepo.audioSourceConfigs);

  /// [audioSourceConfigs] 的合成本身：[saved] 是某份偏好里存的音频源配置（App 当前的，
  /// 或浏览器扩展所选配置的只读视图里的），本地音频库条目（本机已装的库，全局事实）按
  /// 路径合进去。
  List<AudioSourceConfig> audioSourceConfigsFrom(
    List<AudioSourceConfig> saved,
  ) {
    final Map<String, LocalAudioDbEntry> localByPath =
        <String, LocalAudioDbEntry>{
          for (final LocalAudioDbEntry db in localAudioDbs) db.path: db,
        };
    final Set<String> savedLocalPaths = saved
        .where(
          (AudioSourceConfig source) =>
              source.kind == AudioSourceKind.localAudio &&
              localByPath.containsKey(source.path),
        )
        .map((AudioSourceConfig source) => source.path ?? '')
        .where((String value) => value.isNotEmpty)
        .toSet();
    return <AudioSourceConfig>[
      for (final AudioSourceConfig source in saved)
        if (source.kind != AudioSourceKind.localAudio)
          source
        else if (localByPath.containsKey(source.path))
          AudioSourceConfig.localAudio(
            label: localByPath[source.path]!.displayName,
            path: source.path!,
            enabled: localByPath[source.path]!.enabled,
          ),
      for (final LocalAudioDbEntry db in localAudioDbs)
        if (!savedLocalPaths.contains(db.path))
          AudioSourceConfig.localAudio(
            label: db.displayName,
            path: db.path,
            enabled: db.enabled,
          ),
    ];
  }

  List<AudioSourceConfig> get enabledAudioSourceConfigs => audioSourceConfigs
      .where((AudioSourceConfig source) => source.enabled)
      .toList(growable: false);

  List<String> get enabledAudioSources =>
      enabledAudioSourcesFrom(enabledAudioSourceConfigs, audioSources);

  /// [enabledAudioSources] 的推导：[configs] 是已启用的音频源配置，[legacySources] 是
  /// 旧版纯 URL 列表（typed 配置为空时的回退）。
  List<String> enabledAudioSourcesFrom(
    List<AudioSourceConfig> configs,
    List<String> legacySources,
  ) {
    if (configs.isNotEmpty) {
      return configs
          .map((AudioSourceConfig source) {
            switch (source.kind) {
              case AudioSourceKind.fushiRemote:
                return WordAudioResolver.fushiRemoteAudioUrl;
              case AudioSourceKind.localAudio:
                return WordAudioResolver.localAudioUrl;
              case AudioSourceKind.remoteAudio:
                return source.url ?? '';
            }
          })
          .where((String source) => source.isNotEmpty)
          .toList(growable: false);
    }
    final List<String> sources = legacySources
        .where((source) => source != WordAudioResolver.localAudioUrl)
        .toList(growable: false);
    // 删了 master 总开关后，本地音频是否参与 legacy 回退路径，
    // 由「是否存在已启用的本地库」决定（与 typed-config 路径语义一致）。
    if (!localAudioDbs.any((LocalAudioDbEntry e) => e.enabled)) return sources;

    return <String>[WordAudioResolver.localAudioUrl, ...sources];
  }

  void setAudioSources(List<String> sources) =>
      prefsRepo.setAudioSources(sources);

  /// [sourcesByPath] 为指定 path 的**新增** local-audio 库预置子来源偏好，让
  /// 注册同步库时一次写穿（避免随后再调 setLocalAudioDbSources 二次落盘 + 二次推
  /// native）。仅对 [current] 里尚不存在的库生效；已有库的子来源以现存为准（按
  /// path 经 copyWith 继承），不被覆盖。
  Future<void> setAudioSourceConfigs(
    List<AudioSourceConfig> sources, {
    Map<String, List<LocalAudioSourcePref>> sourcesByPath =
        const <String, List<LocalAudioSourcePref>>{},
    DeleteScope scope = DeleteScope.keepLocalOnly,
  }) async {
    await prefsRepo.setAudioSourceConfigs(sources);
    final Map<String, LocalAudioDbEntry> current = <String, LocalAudioDbEntry>{
      for (final LocalAudioDbEntry db in localAudioDbs) db.path: db,
    };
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
        final String? id = await _localAudioContentIdOf(e.value);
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
    await _localAudioManager.setEntries(nextDbs);
    // 新增 / 仍在的源清墓碑（防「删了又加、墓碑还在」）：按内容身份清
    // （HBK-AUDIT-022）；升级前按显示名写下的旧墓碑也一并清掉。setEntries 已从
    // 进程内缓存补上新库的身份，读登记即可。
    for (final LocalAudioDbEntry db in _localAudioManager.entries) {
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
    await _localAudioManager.pruneOrphans(
      nextDbs.map((LocalAudioDbEntry db) => db.path),
    );
  }

  /// 登记条目 [e]（存储 path）的内容身份：登记里存了就用，否则按本机实际落点现算
  /// （后台 isolate，带进程内缓存）。文件不在本机也没存身份返回 null。
  Future<String?> _localAudioContentIdOf(LocalAudioDbEntry e) =>
      resolveLocalAudioContentId(
        e.copyWith(
          path: LocalAudioManager.resolveInternalPath(
            e.path,
            databaseDirectory.path,
          ),
        ),
      );

  /// 删掉内容身份为 [contentId] 的所有本地音频登记（含内部副本文件），返回删掉的
  /// 条数。删除墓碑与互联删除端点只认内容身份（HBK-AUDIT-022）：显示名在各端可以
  /// 不同，同名的可能是另一份库。[contentId] 不是合格身份时什么都不删。
  Future<int> removeLocalAudioByContentId(String contentId) async {
    if (!isLocalAudioContentId(contentId)) return 0;
    final Set<String> paths = <String>{
      for (final LocalAudioDbEntry e in _localAudioManager.entries)
        if (await _localAudioContentIdOf(e) == contentId) e.path,
    };
    if (paths.isEmpty) return 0;
    return _localAudioManager.removeByStoredPaths(paths);
  }

  // 远端查词/查音频共用一个 http.Client，复用 keep-alive TLS 连接（TODO-744：
  // 避免每次查词都新建 client + 重做 DNS/TCP/TLS 握手）。SyncRepository 每次
  // 现读 URL/token，所以服务器配置变更无需失效此 client；进程退出在 dispose 关。
  http.Client? _remoteLookupHttpClient;
  http.Client get _remoteLookupClient => _remoteLookupHttpClient ??= IOClient(
    HttpClient()..connectionTimeout = kInterconnectConnectTimeout,
  );

  Future<String?> lookupRemoteAudio(String expression, String reading) async {
    // 远端音频是否查询由「管理音频来源」对话框里的 fushiRemote 源 enabled 决定
    // （resolveConfigured 只在该源 enabled 时才调用这里）；与词典远端开关 remoteLookupEnabled 无关。
    // await 必须收进 try：原实现直接 return 未 await 的 Future，catch 只能抓同步
    // throw，异步错误全部漏出成 uncaught。
    try {
      return await FushiRemoteLookupClient(
        repo: SyncRepository(_database),
        httpClient: _remoteLookupClient,
      ).lookupAudioUrl(expression: expression, reading: reading);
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

  FushiRemoteLookupService createRemoteLookupService() {
    return _AppModelRemoteLookupService(this);
  }

  FushiRemoteMiningService createRemoteMiningService() {
    return _AppModelRemoteLookupService(this);
  }

  /// 游戏串流主机侧制卡适配器：游戏工作台「开始串流」与接收端远程启动共用这一份，
  /// 两个入口读同一组 gal 制卡偏好。
  ///
  /// 串流卡是替接收端制的，与互联转发 / 浏览器扩展同走 [hostMiningAnkiRepository]：
  /// 遵守本机挖词目标（目标是 Fushi 复习时落复习）。曾直接用裸 Anki 后端，挖词目标
  /// 是复习、又没配 Anki 牌组的主机上每张串流卡都失败。
  FushiGameStreamMiningAdapter createGameStreamMiningAdapter() {
    return FushiGameStreamMiningAdapter(
      repository: () => hostMiningAnkiRepository,
      compression: () => MiningMediaCompression.resolve(
        imageTier: miningImageQuality,
        audioTier: miningAudioQuality,
        format: galMiningAnimatedFormat,
      ),
      imageMode: galMiningImageMode,
      animatedFormat: galMiningAnimatedFormat,
      stillFormat: galMiningStillFormat,
      // 每张卡现读：全局改了 / 换了游戏，下一张串流卡就跟着走（含本游戏覆盖）。
      miningSettings: () => galMiningSettingsForGame(
        GalHookSessionController.instance.activityGameKey,
      ),
      addTitleTag: () => autoAddBookNameToTags,
    );
  }

  /// Windows 主机：把游戏库挂到互联串流服务上，已配对的接收端才能「从库里启动并串流」。
  /// 是否真的允许远程启动由 [PreferencesRepository.gameStreamRemoteLaunchEnabled]
  /// 每次请求实时判定（默认关）。
  void _configureGameStreamLibrary() {
    if (!Platform.isWindows) return;
    final FushiGameStreamLibraryHost library = FushiGameStreamLibraryHost(
      loadGames: () => galgameRepo.load(),
      isLaunchEnabled: () => prefsRepo.gameStreamRemoteLaunchEnabled,
      service: () => syncServerController.gameStreamService,
      startStream: syncServerController.startLaunchedGameStream,
    );
    syncServerController.configureGameStreamLibrary(
      library,
      miningFactory: createGameStreamMiningAdapter,
      // 串流查词的语言归 host：每次开串流按这场会话的游戏条目登记。
      onStreamStarting: ({String? gameId}) async => enterGameLookupLanguage(
        await library.streamGameLanguage(gameId: gameId),
      ),
    );
  }

  FushiRemoteHistoryService createRemoteHistoryService() {
    return _AppModelRemoteLookupService(this);
  }

  /// 构造互联「制卡到服务端」的客户端发送器（供 [ankiRepositoryProvider] 在开关开启时包装
  /// [RemoteMiningAnkiRepository]）。复用与远程查词同一 keep-alive http client + 同一配对目标
  /// （enabled 的 FushiClientUrls），明文 http 候选走复用连接、https 带指纹候选走钉扎 client。
  ///
  /// 卡落到主机的哪里（§4.8）：每台主机按用户的「保存到」，没选过 = 主机默认（带上本机当前 profile
  /// 的 uid）。主机说所选的它没有时，这台主机的「保存到」退回主机默认，再交给 [onTargetUnavailable] 提示。
  FushiRemoteMiningClient createRemoteMiningClient({
    void Function(RemoteMiningTarget? landed)? onTargetUnavailable,
  }) {
    return FushiRemoteMiningClient(
      repo: SyncRepository(_database),
      httpClient: _remoteLookupClient,
      activeProfileUid: () async =>
          _database.profileUidOf(await _database.resolveActiveProfileId()),
      chosenTarget: (String hostId) => mineToServerTargets[hostId],
      onTargetUnavailable: (String hostId, RemoteMiningTarget? landed) {
        if (mineToServerTargets[hostId] == null) return;
        unawaited(setMineToServerTarget(hostId, null));
        onTargetUnavailable?.call(landed);
      },
    );
  }

  // ── 浏览器扩展「试一试」页 ───────────────────────────────────────────
  /// 新手引导装完扩展后给用户验的那张页面的地址。必须是 http（`file://` 在 Chrome 下
  /// 默认不给扩展权限，证明不了任何事），由本机 yomitan-api server 提供，所以 app 在跑
  /// 就一定打得开。
  String get browserExtensionTestPageUrl =>
      'http://127.0.0.1:$fushiApiPort$kBrowserExtensionTestPagePath';

  /// 试用页 HTML：请求到达时才生成——例句按用户**已装词典**的词头语言挑（与引导内查词
  /// 教程同一真相源 [onboardingSampleLanguage]），文案随当前 app 语言。
  String buildBrowserExtensionTestPageHtml() {
    final String language = onboardingSampleLanguage(
      dictionarySourceLanguages: dictionaries.map(
        (Dictionary dictionary) => dictionary.effectiveSourceLanguage,
      ),
      // 这里读的是**已装词典**（引导早已走完），不是引导里的推荐包勾选状态。
      recommendedPackSelected: false,
    );
    return buildBrowserExtensionTestPage(
      sentence: kOnboardingSampleSentences[language]!,
      languageTag: language,
      strings: BrowserExtensionTestPageStrings(
        title: t.browser_extension_test_page_title,
        intro: t.browser_extension_test_page_intro,
        probeChecking: t.browser_extension_test_page_probe_checking,
        probeOk: t.browser_extension_test_page_probe_ok,
        probeMissing: t.browser_extension_test_page_probe_missing,
        stepPopupTitle: t.browser_extension_test_page_step_popup_title,
        stepPopupBody: t.browser_extension_test_page_step_popup_body,
        stepLookupTitle: t.browser_extension_test_page_step_lookup_title,
        stepLookupBody: t.browser_extension_test_page_step_lookup_body,
        sampleLabel: t.browser_extension_test_page_sample_label,
      ),
    );
  }

  // ── yomitan-api server (lifecycle) ──────────────────────────────────
  FushiApiServerManager? _yomitanServerManager;

  /// 启动时自启 Fushi API 服务器（yomitan-api server）撞上的端口；没冲突为 null。
  /// 自启在 `runApp` 之前、且 fire-and-forget，失败时还没有 UI——冲突留在这里，
  /// 由 `installFushiApiPortConflictNotice` 等 Navigator 就绪后弹窗并清回 null。
  final ValueNotifier<int?> fushiApiStartupPortConflict = ValueNotifier<int?>(
    null,
  );

  /// 浏览器扩展网页视频沉浸时间 → 学习统计的桥（POST `/api/extension/study` 的
  /// sink）。与 server manager 同寿命：懒建于 [_ensureYomitanManager]，
  /// [stopFushiApiServer] / 每一代关库前（[addDatabaseCloseQuiescer]）封段等落库。
  BrowserVideoStudyBridge? _browserVideoStudyBridge;

  BrowserVideoStudyBridge _ensureBrowserVideoStudyBridge() {
    final BrowserVideoStudyBridge? existing = _browserVideoStudyBridge;
    if (existing != null) return existing;
    final BrowserVideoStudyBridge bridge = BrowserVideoStudyBridge(
      database: () => database,
      // 暂停且在场时的空闲门：与阅读面 / app 内视频同一设置。
      studyIdleTimeout: () => readingIdleTimeout,
    );
    // 桥本身跟 server manager 同寿命（进程级），但它持 StudyClock 写链：每一代关库前
    // 封段并等写完，否则最后一段丢、或 stop 落在已关闭连接上。幂等，可与
    // stopFushiApiServer 重复调。
    addDatabaseCloseQuiescer(bridge.stopAll);
    return _browserVideoStudyBridge = bridge;
  }

  /// 复习模块（SRS）的 AnkiConnect v6 兼容端点：模块开着时由 `srs_app_runtime.dart`
  /// 注入，关着时为 null（Fushi API 根路径 404，不暴露）。运行中切换立即作用到在跑的
  /// server，下次启动也带上。
  SrsAnkiConnectEndpoint? _srsAnkiConnectEndpoint;

  SrsAnkiConnectEndpoint? get srsAnkiConnectEndpoint => _srsAnkiConnectEndpoint;

  set srsAnkiConnectEndpoint(SrsAnkiConnectEndpoint? endpoint) {
    _srsAnkiConnectEndpoint = endpoint;
    _yomitanServerManager?.ankiConnectEndpoint = endpoint;
  }

  FushiExtensionApiCore? _extensionApiCore;

  // 扩展字体端点的真源（带下载去重 / 串行提交状态）：核心与 server 的字节 / 下载两路
  // 共用一个实例。
  late final BrowserExtensionFontCatalog _browserExtensionFontCatalog =
      BrowserExtensionFontCatalog(this);

  /// 浏览器扩展端点（YouTube 字幕 / 外挂字幕解析 / 在线字幕搜索下载 / 字体列表 /
  /// 弹窗尺寸回写 / 视频沉浸时间）与 HTTP 无关的核心，懒建。Fushi API server 与
  /// app 内浏览器共用这一个实例（在线字幕候选缓存挂在实例上，search→fetch 必须同一个）；
  /// HTTP 服务没开时 app 内浏览器也直接 `extensionApiCore.handle(path, body)`。
  FushiExtensionApiCore get extensionApiCore =>
      _extensionApiCore ??= FushiExtensionApiCore(
        // 「查字幕」：复用用户在 app 设置里配好的全部在线字幕来源，与视频页「找字幕」同一批。
        subtitleRegistryProvider: subtitleSearchRegistry,
        // 字体真源是 app 字体目录（与「自定义字体」页同一份）。
        fontApi: _browserExtensionFontCatalog,
        onExtensionPopupSize: _applyExtensionPopupSize,
        onExtensionStudy: _ensureBrowserVideoStudyBridge().onSample,
        // 反馈 KGC1ifR1a3：扩展 / app 内浏览器看网页视频时收藏当前句 / 视频本身，写 App
        // 收藏夹同一份收藏句（FavoriteSentenceRepository，来源 web）。
        onVideoFavorite: (ExtensionVideoFavoriteRequest request) =>
            handleExtensionVideoFavorite(
              repository: FavoriteSentenceRepository(database),
              request: request,
            ),
        // canvas 渲染的网页阅读器（BookWalker 等）抓图取词：与漫画 / 视频暂停帧同一套 OCR。
        imageOcr: (Uint8List image) =>
            _ensureExtensionImageOcr().recognize(image),
      );

  /// 浏览器扩展 / app 内浏览器抓图取词的识别会话（懒建，设置变了自动换会话；
  /// [dispose] 时关掉，释放模型 isolate 与临时目录）。
  late final OwnedSlot<ExtensionImageOcrService> _extensionImageOcrSlot =
      OwnedSlot<ExtensionImageOcrService>(
        'extensionImageOcr',
        (ExtensionImageOcrService service) => service.close(),
      );

  ExtensionImageOcrService _ensureExtensionImageOcr() =>
      _extensionImageOcrSlot.obtain(
        _processLifetime,
        () => ExtensionImageOcrService(
          prepare: _prepareExtensionImageOcr,
          configKey: () =>
              '$mangaOcrEnginePreference|$mangaOcrLocalModel|'
              '$mangaOcrLensLanguage|$mangaOcrIgnoreFurigana',
        ),
      );

  /// 抓图取词的引擎解析：与漫画在线直读同一口径（引擎偏好 / 本机模型），但用户此刻
  /// 在浏览器里、不在 app 里——不弹任何框：Lens 只在本机已同意过上传漫画页面时才用
  /// （网页阅读器的内容就是漫画 / 书页），不做大模型重读。
  ///
  /// 引擎装配要一个能拿到 `ProviderContainer` 的 context（同
  /// [_autoOcrDownloadedMangaChapter]）；app 还没起完时抛错，这次请求失败、下次重探。
  Future<MangaStreamOcrSetup> _prepareExtensionImageOcr(String workDirPath) {
    final BuildContext? context = navigatorKey.currentContext;
    if (context == null) {
      throw StateError('No navigator context to assemble OCR engines');
    }
    return prepareMangaStreamOcr(
      imageDirPath: workDirPath,
      engines: MangaOcrWizardEngines.resolve(
        context: context,
        db: database,
      ).withoutAiRefinement(),
      preference: MangaOcrEnginePreferenceKey.fromKey(mangaOcrEnginePreference),
      lensLanguage: mangaOcrLensLanguage,
      confirmLensUpload: () =>
          hasGoogleLensDisclosure(scene: GoogleLensDisclosureScene.mangaPages),
    );
  }

  FushiApiServerManager _ensureYomitanManager() {
    final FushiApiServerManager? existing = _yomitanServerManager;
    if (existing != null) return existing;
    return _yomitanServerManager = FushiApiServerManager(
      lookupService: createRemoteLookupService(),
      // BUG-530：注入挖词/历史，让浏览器扩展在 yomitan-api server 上查词+制卡真正可用
      // （扩展被安装助手自动配置指向本 server 的 port/token）。
      miningService: createRemoteMiningService(),
      historyService: createRemoteHistoryService(),
      // BUG-530：主题色随查词响应下发，扩展弹窗实时跟随用户主题色（改主题即生效）。
      themeColorsProvider: browserExtensionThemeColors,
      // 单词音频（1139②）：已启用音频源随查词响应下发，扩展弹窗据此渲染 ♪ 按钮
      // （点击 → /api/lookup/audio 解析 → HTML5 Audio 播放）。
      audioSourcesProvider: () => enabledAudioSources,
      // 查词后自动朗读：与 app 内弹窗/app 外浮窗/剪贴板面板同一个全局偏好（读同一个
      // ReaderFushiSource 真相源），扩展弹窗渲染后自动播首条词发音，不再只能手动点 ♪。
      autoReadOnLookupProvider: () =>
          ReaderFushiSource.instance.autoReadOnLookup,
      // 「统一词典样式」：与 app 内弹窗 / 桌面查词窗同一个偏好（popup_settings_injection
      // 注入的 window.__fushiDictUnifiedStyle），扩展弹窗据此决定是否统一词典配色。
      dictionaryUnifiedStyleProvider: () => dictionaryUnifiedStyle,
      // BUG-726：内置扩展内容指纹随查词响应下发（`extensionBuild`），扩展 background
      // 与自身 FUSHI_DEFAULTS.build 比对，不一致即 chrome.runtime.reload() 从磁盘拉新。
      // 指纹由 refreshBrowserExtensionCopy 在启动时算好缓存；算好前返回 null（字段省略）。
      extensionBuildProvider: () => _browserExtensionBuild,
      // app 当前 UI 语言（Slang languageTag：'en' / 'zh-CN' / 'ja' / 'pt-BR' …）随
      // status 探活的 `locale` 与查词响应的 `appLocale` 下发，扩展弹窗 / 面板文案跟随
      // app 语言；扩展收不到时回落浏览器语言。
      appLocaleProvider: () => LocaleSettings.currentLocale.languageTag,
      // BUG-1718：词典自带 CSS + 用户自定义 CSS 随查词响应按 revision 门控下发，
      // 扩展弹窗才能和 app 内弹窗渲染出同一套词典样式（mdx 词典尤其依赖它）。
      popupDictionaryCssProvider: browserExtensionPopupDictionaryCss,
      // 弹窗尺寸精细化 Phase D：扩展弹窗被拖角调整尺寸后经 bridge 回写的 sink——clamp + 拖即
      // 解锁 + 只写扩展键（下次查词 browserExtensionThemeColors 读新 extensionPopupEffectiveSize
      // 即以新尺寸下发，闭环）。
      onExtensionPopupSize: _applyExtensionPopupSize,
      // 扩展网页视频沉浸时间：每条播放样本喂给桥 → 每个 mediaKey 一个
      // VideoWatchTracker + StudyClock（只计首次覆盖，与视频页同口径）。
      onExtensionStudy: _ensureBrowserVideoStudyBridge().onSample,
      // 反馈 PtsjrnVmH9：扩展在统计中的网页视频页上查词 / 制卡，记到该视频名下
      // （查词 / 制卡计数与 app 内视频页同一张表、同一来源 video）。
      onExtensionStudyActivity: _ensureBrowserVideoStudyBridge().onActivity,
      // BUG-3141：扩展查词弹窗 ☆/★ 收藏。浏览器同属「app 外查词表面」，与 app 外浮窗 /
      // 剪贴板面板的 favoriteEntry / favoriteCheck 走同一份读写（跨源判 / 跨源删 / 单源写）。
      onExtensionFavorite: _browserExtensionFavorite,
      // 浏览器扩展连接探活：扩展任一端点命中即刷新 last-seen 时间戳，供扩展管理页
      // 的「验证插件已正常启用」连接检测显示（扩展 SW 启动时主动打 /api/extension/status，
      // 故装完扩展即刷新，无需用户先划词）。
      onExtensionSeen: () => _browserExtensionLastSeenAt = DateTime.now(),
      // BUG-1079：扩展经 /api/extension/status 请求体自报「浏览器中实际加载的 build」。
      // 记到 ValueNotifier 供扩展管理页与内置指纹比对：不一致 = 扩展自更新未生效
      // （用户从别的目录加载 / reload 失败），页面显示更新警示条。
      onExtensionReport: (String build, String? version) {
        _browserExtensionReportedAt = DateTime.now();
        browserExtensionReportedBuild.value = build;
      },
      // 「查字幕」扩展桥：Side Panel 搜索/下载字幕经 /api/subtitle/{search,fetch}
      // 复用**用户在 app 设置里配好的全部在线字幕来源**（Jimaku / OpenSubtitles /
      // AJATT），与视频页的「找字幕」同一批 provider；一个都没配时端点回 no-provider。
      subtitleRegistryProvider: subtitleSearchRegistry,
      // 新手引导「试一试」页：GET /onboarding/extension-test 到达时才生成 HTML。
      extensionTestPageProvider: buildBrowserExtensionTestPageHtml,
      // 扩展字幕外观「字体」下拉框：字体真源是 app 字体目录（与「自定义字体」页
      // 同一份 font_catalog 偏好 + custom_fonts 目录），推荐字体下载也走页面同一套
      // FontDownloadService，扩展装的字体在 app 里立刻可用。
      fontApi: _browserExtensionFontCatalog,
      // 复习（SRS）扩展端点：模块开着时 SrsAppHost.current 非 null；关着时 404。
      srsApiProvider: () => SrsAppHost.current,
      // 反馈 biLEesNqWb：扩展手动选配置 + 「浏览器」媒体类型绑定——按解析出的配置的只读
      // 设置视图处理扩展请求，不切换 App 的激活配置。
      profileApi: browserExtensionProfileApi,
      // 上面四个扩展端点依赖的同一份核心：server 与 app 内浏览器共用一个实例。
      extensionApiCore: extensionApiCore,
      tokenizer: JapaneseLanguage.instance.textsToWordsWithReadingsInBackground,
    )..ankiConnectEndpoint = _srsAnkiConnectEndpoint;
  }

  /// BUG-3141：浏览器扩展查词弹窗收藏的 app 侧实现（`/api/extension/favorite`）。
  Future<bool> _browserExtensionFavorite(ExtensionFavoriteRequest request) =>
      overlayToggleOrCheckFavoriteWord(
        db: database,
        toggle: request.toggle,
        expression: request.expression,
        reading: request.reading,
        addSourceType: overlayStatSourceType(),
        dateKey: FushiDatabase.statDateKeyOf(DateTime.now()),
        glossary: request.glossary,
        sentence: request.sentence,
      );

  /// 反馈 biLEesNqWb：浏览器扩展选配置的 app 侧实现（列配置 + 解析扩展请求按哪份配置
  /// 处理：扩展所选 > 「浏览器」媒体类型绑定 > 跟随 App，都不切换 App）。由 main.dart 在
  /// initialise() 之前注入（server 在 initialise 内启动）；未注入时扩展的配置列表端点
  /// 404、请求头被忽略，所有扩展请求按 App 当前生效的设置处理。
  ExtensionProfileApi? browserExtensionProfileApi;

  /// 反馈 biLEesNqWb：按 [view]（某个**非激活**配置的只读设置视图）处理一次浏览器扩展
  /// 请求的服务组。查词 / 制卡 / 查重 / 单词音频 / 在 Anki 中打开，以及随查词响应下发的
  /// 弹窗设置（主题 / 列数 / 字号 / 尺寸 / 自动朗读 / 统一样式 / 词典 CSS 与字体 / 音频源）
  /// 全部从 [view] 读；App 的激活配置、全局偏好与缓存里 App 自己的条目一概不动。
  ExtensionRequestServices extensionRequestServicesForView(
    ProfileSettingsView view,
  ) {
    final _AppModelRemoteLookupService service = _AppModelRemoteLookupService(
      this,
      view,
    );
    return ExtensionRequestServices(
      lookup: service,
      mining: service,
      themeColorsProvider: (String? colorScheme) =>
          browserExtensionThemeColorsForView(view, colorScheme),
      audioSourcesProvider: () => enabledAudioSourcesFrom(
        audioSourceConfigsFrom(view.prefs.audioSourceConfigs)
            .where((AudioSourceConfig source) => source.enabled)
            .toList(growable: false),
        view.prefs.audioSources,
      ),
      autoReadOnLookupProvider: () =>
          ReaderFushiSource.instance.autoReadOnLookupIn(view.prefsMap),
      dictionaryUnifiedStyleProvider: () => view.prefs.dictionaryUnifiedStyle,
      popupDictionaryCssProvider: () =>
          browserExtensionPopupDictionaryCssForView(view),
      srsApiProvider: () => extensionSrsApiForView(view),
    );
  }

  /// 浏览器扩展所选的非激活配置启用过的词典字体路径（规范化）。扩展按路径取字体字节
  /// （`/api/extension/fonts/dictionary`）时，白名单在 App 当前配置的字体之外也认它们。
  final Set<String> extensionProfileViewDictionaryFontPaths = <String>{};

  /// 按 [view] 替浏览器扩展制卡 / 查重 / 在 Anki 中打开用的仓库：同一个本机 Anki 后端，
  /// 设置（牌组 / 笔记类型 / 字段映射 / 标签 / 查重范围）读 [view] 的只读存储。
  ///
  /// 与 [hostMiningAnkiRepository] 一样不套待发队列（扩展自己有队列）。[view] 的挖词目标是
  /// Fushi 复习（且复习模块开着，模块开关是整台设备的）时，与 `hostMiningAnkiRepositoryProvider`
  /// 同形地包一层 [SrsMiningAnkiRepository]：制卡 / 查重 / 同词反查 / 在复习里打开都走**那份
  /// 配置**的复习副本（[extensionSrsMinerForView]），不碰 App 激活配置的复习、也不改发 Anki。
  BaseAnkiRepository hostMiningRepositoryForView(ProfileSettingsView view) {
    if (!moduleVisibility.isEnabled(ModuleId.srs) ||
        SrsMiningTarget.fromWire(view.prefs.srsMiningTarget) !=
            SrsMiningTarget.srs) {
      return platformServices.createAnkiRepository(
        settingsStore: view.ankiSettingsStore,
      );
    }
    return _reviewMiningRepositoryForView(view);
  }

  /// 不论 [view] 自己的挖词目标，落进它那份配置复习副本的仓库（Anki 设置同样读 [view]）。
  BaseAnkiRepository _reviewMiningRepositoryForView(ProfileSettingsView view) =>
      SrsMiningAnkiRepository(
        inner: platformServices.createAnkiRepository(
          settingsStore: view.ankiSettingsStore,
        ),
        miner: () => extensionSrsMinerForView(view),
        openNote: (String noteId) => extensionSrsOpenNote(view, noteId),
      );

  /// 互联主机的「保存到」（§4.8）：手机挑本机的 Anki 牌组 / 各配置的复习与牌组。见
  /// [HostRemoteMiningTargets]。
  late final HostRemoteMiningTargets hostRemoteMiningTargets =
      HostRemoteMiningTargets(
        defaultKind: () =>
            moduleVisibility.isEnabled(ModuleId.srs) &&
                hostSrsMiningTarget == SrsMiningTarget.srs
            ? kRemoteMiningKindReview
            : kRemoteMiningKindAnki,
        defaultRepository: () => hostMiningAnkiRepository,
        ankiRepository: () => platformServices.createAnkiRepository(),
        reviewCatalog: _hostReviewMiningCatalog,
        reviewRepository: _hostReviewMiningRepository,
        reviewMiner: _hostReviewMiningMiner,
        toResult: remoteMineResultFromOutcome,
      );

  /// 本机复习此刻能落到的配置：激活配置 + srs.db 里已有复习数据的其它配置。复习模块关着 / 未装配时 null。
  Future<HostReviewMiningCatalog?> _hostReviewMiningCatalog() async {
    final SrsProfileStores Function()? reader = srsProfileStoresReader;
    if (reader == null || !moduleVisibility.isEnabled(ModuleId.srs)) {
      return null;
    }
    final SrsProfileStores stores = reader();
    final String active = await database.resolveActiveProfileUid();
    if (active.isEmpty) return null;
    final List<HostReviewMiningProfile> profiles = <HostReviewMiningProfile>[];
    for (final ProfileRow row in await database.getAllProfiles()) {
      final String uid = await database.profileUidOf(row.id);
      if (uid == active || await stores.hasReviewData(uid)) {
        profiles.add(HostReviewMiningProfile(uid: uid, name: row.name));
      }
    }
    return HostReviewMiningCatalog(activeProfile: active, profiles: profiles);
  }

  /// uid 为 [profileUid] 的非激活配置的设置视图；是激活配置 / 不存在时 null。
  Future<ProfileSettingsView?> _hostProfileViewForUid(String profileUid) async {
    final int activeId = await database.resolveActiveProfileId();
    for (final ProfileRow row in await database.getAllProfiles()) {
      if (row.id == activeId) continue;
      if (await database.profileUidOf(row.id) != profileUid) continue;
      return interconnectProfileRepository().loadSettingsView(row.id);
    }
    return null;
  }

  /// 落进 [profileUid] 那份复习的仓库：激活配置用激活副本 + 激活配置的复习落点（不叠本机作品会话，与
  /// `hostMiningAnkiRepositoryProvider` 同口径）；别的配置读它的设置视图。
  Future<BaseAnkiRepository?> _hostReviewMiningRepository(
    String profileUid,
  ) async {
    if (srsProfileStoresReader == null) return null;
    if (profileUid == await database.resolveActiveProfileUid()) {
      return SrsMiningAnkiRepository(
        inner: platformServices.createAnkiRepository(),
        miner: () => _hostReviewMiningMiner(profileUid),
        openNote: (String noteId) async =>
            await SrsAppHost.current?.openNote(noteId) ?? false,
      );
    }
    final ProfileSettingsView? view = await _hostProfileViewForUid(profileUid);
    return view == null ? null : _reviewMiningRepositoryForView(view);
  }

  /// [profileUid] 那份复习的制卡器（落点读那份配置的设置）。打不开时 null；库在换代途中原样抛出代际异常
  /// （[SrsMinerResolver] 的契约，BUG-5085：替对端制卡回带分类码的失败，而不是「复习不可用」）。
  Future<SrsMiner?> _hostReviewMiningMiner(String profileUid) async {
    final SrsProfileStores Function()? reader = srsProfileStoresReader;
    if (reader == null) return null;
    try {
      if (profileUid == await database.resolveActiveProfileUid()) {
        return await reader().minerFor(
          profileUid: profileUid,
          destination: hostSrsMiningDestination,
          fallbackRolloverHour: () => statDayResetHour,
        );
      }
      final ProfileSettingsView? view = await _hostProfileViewForUid(
        profileUid,
      );
      return view == null ? null : await extensionSrsMinerForView(view);
    } catch (e, stack) {
      if (isSrsGenerationBlocked(e)) rethrow;
      ErrorLogService.instance.log('hostReviewMiningMiner', e, stack);
      return null;
    }
  }

  /// 读 `srsProfileStoresProvider` 的委托（各配置的复习副本登记处）。AppModel 不在 Riverpod
  /// 图里，由 main.dart 在根容器建好后注入；未注入（测试 / 弹窗进程）时按「复习不可用」处理。
  SrsProfileStores Function()? srsProfileStoresReader;

  /// 在复习里打开某份配置的一条笔记（编辑页套那份配置的副本，见 `srsPushNoteEditor`）。
  /// 由 main.dart 注入；未注入时打不开（回 false）。
  Future<bool> Function(SrsMiner miner, String noteId)? srsProfileNoteOpener;

  /// [prefs] 里的复习制卡落点（牌组 / 笔记类型 / 字段映射）。
  static SrsMiningDestination srsMiningDestinationIn(
    PreferencesRepository prefs,
  ) => SrsMiningDestination(
    deckId: prefs.srsMiningDeckId,
    noteTypeId: prefs.srsMiningNoteTypeId,
    fieldMappingsByType: prefs.srsMiningFieldMappings,
  );

  /// [view] 那份配置的复习制卡器：同一个 srs.db 句柄上那个配置 uid 的副本 + 它的媒体目录，
  /// 落点 / 日界读 [view]。复习不可用（模块关着 / 未注入）时为 null；打开失败留痕后同样为 null
  /// （制卡回「复习不可用」失败、查重回不重复——与激活配置的 `_readSrsMiner` 同一契约）。库在换代途中
  /// 原样抛出代际异常（[SrsMinerResolver] 的契约，BUG-5085）：制卡据它回「去复习页完成升级」。
  Future<SrsMiner?> extensionSrsMinerForView(ProfileSettingsView view) async {
    final SrsProfileStores Function()? reader = srsProfileStoresReader;
    if (reader == null) return null;
    try {
      return await reader().minerFor(
        profileUid: await database.profileUidOf(view.profileId),
        destination: srsMiningDestinationIn(view.prefs),
        fallbackRolloverHour: () => view.prefs.statDayResetHour,
      );
    } catch (e, stack) {
      if (isSrsGenerationBlocked(e)) rethrow;
      ErrorLogService.instance.log('extensionSrsMinerForView', e, stack);
      return null;
    }
  }

  /// 打开笔记 / 词状态这类探测用的 [extensionSrsMinerForView]：库在换代途中与复习不可用同一个答案（null → 打不开 /
  /// 没有状态），与激活配置那条链的探测同口径（`SrsMiningAnkiRepository._probeMiner`）。
  Future<SrsMiner?> _extensionSrsMinerProbe(ProfileSettingsView view) async {
    try {
      return await extensionSrsMinerForView(view);
    } on Object catch (e) {
      if (isSrsGenerationBlocked(e)) return null;
      rethrow;
    }
  }

  /// 在复习里打开 [view] 那份配置的笔记 [noteId]。
  Future<bool> extensionSrsOpenNote(
    ProfileSettingsView view,
    String noteId,
  ) async {
    final Future<bool> Function(SrsMiner, String)? open = srsProfileNoteOpener;
    if (open == null) return false;
    final SrsMiner? miner = await _extensionSrsMinerProbe(view);
    return miner != null && await open(miner, noteId);
  }

  /// 浏览器扩展复习标记（`/api/srs/*`）按 [view] 那份配置的复习处理：词状态读它的副本，点标记
  /// 打开它的笔记。复习模块关着时为 null（端点 404，与激活配置同一判据：[SrsAppHost.current]）。
  SrsExtensionApi? extensionSrsApiForView(ProfileSettingsView view) {
    if (SrsAppHost.current == null) return null;
    return SrsAppHost(
      readStore: () async => (await _extensionSrsMinerProbe(view))?.store,
      openNote: (String noteId) => extensionSrsOpenNote(view, noteId),
      // 扩展不经这个入口打开浏览页。
      openBrowse: () async => false,
    );
  }

  /// 读 `ankiRepositoryProvider` 的委托（待发队列 / 自动重排 / 转发互联主机都在那条
  /// 装饰器链里）。AppModel 不在 Riverpod 图里，由 main.dart 在根容器建好后注入。
  BaseAnkiRepository Function()? ankiRepositoryReader;

  /// **本机用户**在 app 外的制卡入口（Windows 查词浮窗 / gal 浮窗 / Android 原生悬浮窗）
  /// 用的仓库——必须与 app 内入口是同一条装饰器链，否则 Anki 没开时卡直接丢、
  /// 不自动重排、「制卡到互联主机」不生效。
  ///
  /// 替**别的设备**制卡的入口（互联主机收转发、浏览器扩展、游戏串流）不走这里：
  /// 对端有自己的待发队列，主机侧再排一次会让「送没送到」变得不确定。
  /// 未注入（测试、弹窗 / 悬浮词典引擎）时退回裸后端，与注入前行为一致。
  BaseAnkiRepository get miningAnkiRepository =>
      ankiRepositoryReader?.call() ?? platformServices.createAnkiRepository();

  /// 读 `hostMiningAnkiRepositoryProvider` 的委托，由 main.dart 注入。
  BaseAnkiRepository Function()? hostMiningRepositoryReader;

  /// 替**别的设备**制卡的入口（互联主机收转发、浏览器扩展）用的仓库：裸本机后端，
  /// 但遵守本机挖词目标（目标是 Fushi 复习时落复习）。未注入时退回裸后端。
  BaseAnkiRepository get hostMiningAnkiRepository =>
      hostMiningRepositoryReader?.call() ??
      platformServices.createAnkiRepository();

  // BUG-726：内置扩展指纹缓存（refreshBrowserExtensionCopy 启动时填充）。
  String? _browserExtensionBuild;

  /// BUG-726：当前 app 内置浏览器扩展的内容指纹（build）。扩展管理页显示版本、
  /// 判断磁盘副本是否最新。启动时由 [refreshBrowserExtensionCopy] 异步算好，算好前为 null。
  String? get browserExtensionBuild => _browserExtensionBuild;

  // 浏览器扩展连接探活：last-seen 时间戳。yomitan-api server 收到任一扩展端点请求即
  // 刷新（见 [_ensureYomitanManager] 的 onExtensionSeen）。扩展管理页据此判断「插件是否
  // 已正常启用并连上本机」。null = 从未收到过扩展请求。
  DateTime? _browserExtensionLastSeenAt;

  /// 浏览器扩展最近一次访问本机 yomitan-api server 的时间（null = 从未连上）。
  /// 扩展管理页「验证插件已正常启用」据此判断连接状态。
  DateTime? get browserExtensionLastSeenAt => _browserExtensionLastSeenAt;

  /// BUG-1079：扩展自报的「浏览器中实际加载的 build」（/api/extension/status 请求体）。
  /// null = 从未上报（旧扩展发 '{}' / 从未连接）。扩展管理页用 ValueListenableBuilder
  /// 订阅，与 [browserExtensionBuild] 比对：不一致即显示「扩展需手动重新加载」警示。
  final ValueNotifier<String?> browserExtensionReportedBuild =
      ValueNotifier<String?>(null);

  // BUG-1079：最近一次扩展自报版本的时间戳（内存态，与 last-seen 同生命周期）。
  DateTime? _browserExtensionReportedAt;

  /// BUG-1079：扩展最近一次自报版本的时间（null = 从未上报）。
  DateTime? get browserExtensionReportedAt => _browserExtensionReportedAt;

  /// BUG-726：把已解压的浏览器扩展副本刷新到当前 app 内置版本（详见
  /// [refreshBundledBrowserExtensionIfStale]），并缓存内置指纹供查词响应下发。
  /// 只在有扩展安装引导的平台跑（[browserExtensionInstallAvailableOn]）；iOS no-op。
  Future<void> refreshBrowserExtensionCopy() async {
    if (!browserExtensionInstallAvailableOn(defaultTargetPlatform)) return;
    _browserExtensionBuild = await bundledBrowserExtensionFingerprint();
    await refreshBundledBrowserExtensionIfStale(
      serverConfig: BrowserExtensionServerConfig(
        host: '127.0.0.1',
        port: fushiApiPort,
        token: fushiApiKey,
      ),
    );
  }

  Future<void> startFushiApiServer() async {
    try {
      await _ensureYomitanManager().start(
        port: fushiApiPort,
        apiKey: fushiApiKey,
        accessPolicy: fushiApiAccessPolicy,
      );
      // 用户在提醒弹出前已从别处把服务器开起来：过时的冲突不再弹。
      fushiApiStartupPortConflict.value = null;
    } on SyncServerPortInUseException {
      await setFushiApiServerEnabled(false);
      rethrow;
    }
  }

  Future<void> stopFushiApiServer() async {
    await _yomitanServerManager?.stop();
    // server 停了就不会再来样本：把扩展视频正在统计的段封掉、等最后一笔落库。
    await _browserVideoStudyBridge?.stopAll();
  }

  /// TODO-1266：浏览器扩展「安装助手」调用——「装完即用」。确保 yomitan-api server 就绪，
  /// 让扩展装完即可连上本机 app，不必用户再手动去设置里开 server（省掉装完 401 连不上）。
  ///
  /// 幂等 + 不覆盖既有真值（安全 + 向后兼容）：
  /// - token：仅当 [fushiApiKey] 为空时才生成一枚随机 token 并落盘；**绝不覆盖**用户手填
  ///   或此前已配对的非空 token（覆盖会踢掉扩展已保存的 token 造成 401）。播种在启动/注入前
  ///   完成，保证 server 实际使用的 token 与随后注入扩展 `fushi-defaults.js` 的 token 一致。
  /// - server：仅当当前未启用时才置位并启动；已启用则**跳过不重启**（不打断在跑的 server、
  ///   不干扰活动连接）。[startFushiApiServer] 本身也幂等（管理器 `if (_server != null)`）。
  ///
  /// 返回 true 表示 server 现在已启用（且预期在运行）；false 表示因端口占用启动失败
  /// （此时 [startFushiApiServer] 已把 [fushiApiServerEnabled] 复位为 false，
  /// 调用方据此提示用户端口冲突）。
  Future<bool> ensureFushiApiServerForBrowserExtension() async {
    // token 就绪：空才播种，非空保留（不覆盖）。用与 sync server 同款的密码学安全随机源。
    if (fushiApiKey.isEmpty) {
      await setFushiApiKey(FushiSyncServer.generateToken());
    }
    // 已启用：按「跳过不重启」要求直接返回；token 已就绪且与注入值一致。
    if (fushiApiServerEnabled) {
      return true;
    }
    await setFushiApiServerEnabled(true);
    try {
      await startFushiApiServer();
    } on SyncServerPortInUseException {
      // startFushiApiServer 已在抛前把开关复位为 false。
      return false;
    }
    return true;
  }

  // ── local audio DB (delegated to LocalAudioManager) ─────────────────

  List<LocalAudioDbEntry> get localAudioDbs => _localAudioManager.entries;

  /// [localAudioDbs] 的 path 归一到本机实际文件位置（见
  /// [LocalAudioManager.entriesOnThisDevice]）。互联同步只认这份：存储 path 可能
  /// 是别的设备的（BUG-3702）。
  List<LocalAudioDbEntry> get localAudioDbsOnThisDevice =>
      _localAudioManager.entriesOnThisDevice;

  /// 把外部音频库文件拷进库目录，返回内部副本 entry（不写 prefs、不通知 native）。
  /// 持久化交给后续 [setAudioSourceConfigs]。
  ///
  /// [reference]=true（仅桌面）时跳过复制、直接引用用户原路径（BUG-483），不在
  /// AppData 留副本；临时副本不可引用，调用方按选择结果的实际出处决定。
  Future<LocalAudioDbEntry> importLocalAudioDbFile(
    String sourcePath, {
    required String displayName,
    bool reference = false,
  }) => _localAudioManager.importFile(
    sourcePath,
    displayName: displayName,
    reference: reference,
  );

  Future<void> setLocalAudioDbs(List<LocalAudioDbEntry> dbs) =>
      _localAudioManager.setEntries(dbs);

  /// 修复旧版本保存的临时缓存引用后再绑定，主入口与弹窗入口共用。
  Future<void> _prepareLocalAudioForPlayback() async {
    try {
      await _localAudioManager.migrateTemporaryReferences(temporaryDirectory);
    } catch (error, stack) {
      // 迁移事务失败已恢复旧配置；发音库故障不能阻止用户打开书籍和诊断页。
      ErrorLogService.instance.log('AppModel.migrateLocalAudio', error, stack);
    }
    await _localAudioManager.bindForNativeHandler();
  }

  Future<bool> isLocalAudioDbAvailable(String storedPath) async {
    final String resolved = LocalAudioManager.resolveInternalPath(
      storedPath,
      databaseDirectory.path,
    );
    return File(resolved).exists();
  }

  /// 枚举一个本地音频库内的全部子来源名（用于「编辑来源」对话框）。
  Future<List<String>> listLocalAudioSources(String path) =>
      TtsChannel.instance.listLocalAudioSources(path);

  /// 该库当前已存的子来源偏好（优先级序 + 逐源启用）；未配置返回空。
  List<LocalAudioSourcePref> sourcePrefsForLocalDb(String path) {
    for (final LocalAudioDbEntry e in _localAudioManager.entries) {
      if (e.path == path) return e.sources;
    }
    return const <LocalAudioSourcePref>[];
  }

  /// 设置某库的子来源偏好，立即持久化并重推 native。
  Future<void> setLocalAudioDbSources(
    String path,
    List<LocalAudioSourcePref> prefs,
  ) async {
    await _localAudioManager.setSourcesFor(path, prefs);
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
  Future<void> importSyncedLocalAudioDb(LocalAudioPackageContents c) async {
    final List<AudioSourceConfig> configs = audioSourceConfigs;
    final String? incomingId = isLocalAudioContentId(c.contentId)
        ? c.contentId
        : await computeLocalAudioContentIdInBackground(c.dbFile.path);
    final Map<String, LocalAudioDbEntry> entryByPath =
        <String, LocalAudioDbEntry>{
          for (final LocalAudioDbEntry e in _localAudioManager.entries)
            e.path: e,
        };
    int existingIndex = -1;
    for (int i = 0; i < configs.length; i++) {
      final AudioSourceConfig s = configs[i];
      if (s.kind != AudioSourceKind.localAudio) continue;
      final String stored = s.path ?? '';
      final bool available = await isLocalAudioDbAvailable(stored);
      final String? storedId = entryByPath[stored]?.contentId;
      final String? id = available
          ? await resolveLocalAudioContentId(
              LocalAudioDbEntry(
                path: LocalAudioManager.resolveInternalPath(
                  stored,
                  databaseDirectory.path,
                ),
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
    final LocalAudioDbEntry entry = await importLocalAudioDbFile(
      c.dbFile.path,
      displayName: label,
    );
    if (existing != null) {
      final List<LocalAudioSourcePref> keptSources = sourcePrefsForLocalDb(
        existing.path ?? '',
      );
      final List<LocalAudioSourcePref> sources = keptSources.isNotEmpty
          ? keptSources
          : c.sources;
      await setAudioSourceConfigs(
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
    await setAudioSourceConfigs(
      <AudioSourceConfig>[...audioSourceConfigs, cfg],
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
    } catch (error, stack) {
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
    await _localAudioManager.backfillContentIds();
    final Map<String, String> idByPath = <String, String>{
      for (final LocalAudioDbEntry e in _localAudioManager.entries)
        if (isLocalAudioContentId(e.contentId)) e.path: e.contentId!,
    };
    final List<AudioSourceConfig> configs = audioSourceConfigs;
    final List<AudioSourceConfig> next = <AudioSourceConfig>[];
    final Map<String, int> keptIndexById = <String, int>{};
    int removed = 0;
    for (final AudioSourceConfig s in configs) {
      final String? id = s.kind == AudioSourceKind.localAudio
          ? idByPath[s.path ?? '']
          : null;
      // 只收两边文件都在本机的重复：悬空引用的身份来自别的设备，留给同步修。
      if (id == null || !await isLocalAudioDbAvailable(s.path ?? '')) {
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
    await setAudioSourceConfigs(next);
    notifyListeners();
    return removed;
  }

  // ── UI visibility (delegated) ────────────────────────────────────────

  bool get showMediaNotification => prefsRepo.showMediaNotification;
  void toggleShowMediaNotification() => prefsRepo.toggleShowMediaNotification();
  Future<void> setShowMediaNotification(bool value) =>
      prefsRepo.setShowMediaNotification(value);

  bool get listeningReminderEnabled => prefsRepo.listeningReminderEnabled;
  Future<void> setListeningReminderEnabled({required bool value}) =>
      prefsRepo.setListeningReminderEnabled(value: value);

  int get listeningReminderMinutes => prefsRepo.listeningReminderMinutes;
  Future<void> setListeningReminderMinutes(int value) =>
      prefsRepo.setListeningReminderMinutes(value);

  bool get showFloatingLyric => prefsRepo.showFloatingLyric;
  Future<void> setShowFloatingLyric(bool value) =>
      prefsRepo.setShowFloatingLyric(value);

  /// TODO-1069/1070：悬浮字幕「用户意图」开关的唯一语义入口（设置页开关委托此处）。
  ///
  /// 历史 bug：设置页开关只裸写 [setShowFloatingLyric] 旁路，不真正拉起/隐藏原生
  /// 悬浮窗——「意图 pref」与「窗实际可见」两语义混用，导致设置页置位与书内翻转
  /// （[toggleFloatingLyricFromControls]）显隐反相、开关不即时。此方法把两语义收成
  /// 一个「置位（非翻转）+ 有会话时原子拉/隐窗 + 写意图 pref」的入口：
  /// - 有活动会话：先按 [value] 拉起/隐藏原生窗（拉起可能因缺 overlay 权限失败，此
  ///   时不写 pref、返回 false，由调用方提示）。窗与 pref 保持同步。
  /// - 无活动会话：仅置意图 pref；下次进书 `_startBackgroundSurfaces` 以同一 pref 为
  ///   唯一门控自动拉起，退书 `stop()` 隐窗时不改意图 pref（保持用户意图）。
  ///
  /// 返回 false 表示开启失败（缺 overlay 权限等），pref 维持原值。
  Future<bool> setFloatingLyricEnabled(bool value) async {
    if (value == showFloatingLyric && !audiobookSession.isActive) {
      // 无会话且意图未变：幂等 no-op。
      return true;
    }
    if (audiobookSession.isActive) {
      // 有活动会话：拉/隐窗要与 pref 原子同步。toggleFloatingLyric 按「当前显隐」
      // 翻转，这里以意图 pref 当作「当前显隐」的真值（二者已同步），把翻转转成置位。
      final bool currentlyShown = showFloatingLyric;
      if (value != currentlyShown) {
        final bool ok = await audiobookSession.toggleFloatingLyric(
          currentlyOn: currentlyShown,
        );
        if (!ok) return false;
      }
    }
    await setShowFloatingLyric(value);
    notifyListeners();
    return true;
  }

  double get floatingLyricFontSize => prefsRepo.floatingLyricFontSize;
  Future<void> setFloatingLyricFontSize(double value) =>
      prefsRepo.setFloatingLyricFontSize(value);

  bool get floatingLyricClickLookup => prefsRepo.floatingLyricClickLookup;
  Future<void> setFloatingLyricClickLookup(bool value) =>
      prefsRepo.setFloatingLyricClickLookup(value);

  // BUG-1095: galgame Hook 台词浮窗字号（逻辑 px），与窗高解耦后的唯一真值。
  double get galHookTextFontSize => prefsRepo.galHookTextFontSize;
  Future<void> setGalHookTextFontSize(double value) =>
      prefsRepo.setGalHookTextFontSize(value);

  double get galHookTextLetterSpacing => prefsRepo.galHookTextLetterSpacing;
  Future<void> setGalHookTextLetterSpacing(double value) =>
      prefsRepo.setGalHookTextLetterSpacing(value);

  double get galHookTextLineHeight => prefsRepo.galHookTextLineHeight;
  Future<void> setGalHookTextLineHeight(double value) =>
      prefsRepo.setGalHookTextLineHeight(value);

  bool get galHookTextBold => prefsRepo.galHookTextBold;
  Future<void> setGalHookTextBold(bool value) =>
      prefsRepo.setGalHookTextBold(value);

  String get galHookTextAlignment => prefsRepo.galHookTextAlignment;
  Future<void> setGalHookTextAlignment(String value) =>
      prefsRepo.setGalHookTextAlignment(value);

  String get galHookTextVerticalAlignment =>
      prefsRepo.galHookTextVerticalAlignment;
  Future<void> setGalHookTextVerticalAlignment(String value) =>
      prefsRepo.setGalHookTextVerticalAlignment(value);

  int get galHookTextColor => prefsRepo.galHookTextColor;
  Future<void> setGalHookTextColor(int value) =>
      prefsRepo.setGalHookTextColor(value);

  int get galHookTextBackgroundColor => prefsRepo.galHookTextBackgroundColor;
  Future<void> setGalHookTextBackgroundColor(int value) =>
      prefsRepo.setGalHookTextBackgroundColor(value);

  double get galHookTextBackgroundOpacity =>
      prefsRepo.galHookTextBackgroundOpacity;
  Future<void> setGalHookTextBackgroundOpacity(double value) =>
      prefsRepo.setGalHookTextBackgroundOpacity(value);

  int get galHookTextOutlineColor => prefsRepo.galHookTextOutlineColor;
  Future<void> setGalHookTextOutlineColor(int value) =>
      prefsRepo.setGalHookTextOutlineColor(value);

  double get galHookTextOutlineWidth => prefsRepo.galHookTextOutlineWidth;
  Future<void> setGalHookTextOutlineWidth(double value) =>
      prefsRepo.setGalHookTextOutlineWidth(value);

  double get galHookTextPadding => prefsRepo.galHookTextPadding;
  Future<void> setGalHookTextPadding(double value) =>
      prefsRepo.setGalHookTextPadding(value);

  double get galHookTextCornerRadius => prefsRepo.galHookTextCornerRadius;
  Future<void> setGalHookTextCornerRadius(double value) =>
      prefsRepo.setGalHookTextCornerRadius(value);

  // KiriKiri 游戏内查词总开关（仅 Windows）：开着时命中的字会在**游戏渲染树内部**
  // 弹出与 app 内逐像素一致的词典卡片。
  bool get galIngameLookupEnabled => prefsRepo.galIngameLookupEnabled;
  Future<void> setGalIngameLookupEnabled(bool value) =>
      prefsRepo.setGalIngameLookupEnabled(value);

  // hook 台词浮窗的交互偏好四件套（仅 Windows 生效）。
  bool get galHookClickLookup => prefsRepo.galHookClickLookup;
  Future<void> setGalHookClickLookup(bool value) =>
      prefsRepo.setGalHookClickLookup(value);

  int get galHookLookupTrigger => prefsRepo.galHookLookupTrigger;
  Future<void> setGalHookLookupTrigger(int value) =>
      prefsRepo.setGalHookLookupTrigger(value);

  bool get galHookToolbarAutoHide => prefsRepo.galHookToolbarAutoHide;
  Future<void> setGalHookToolbarAutoHide(bool value) =>
      prefsRepo.setGalHookToolbarAutoHide(value);

  bool get galHookToolbarLabels => prefsRepo.galHookToolbarLabels;
  Future<void> setGalHookToolbarLabels(bool value) =>
      prefsRepo.setGalHookToolbarLabels(value);

  bool get galHookPassThroughBlocksMouse =>
      prefsRepo.galHookPassThroughBlocksMouse;
  Future<void> setGalHookPassThroughBlocksMouse(bool value) =>
      prefsRepo.setGalHookPassThroughBlocksMouse(value);
  // 折叠「同一句台词的多次快照」。TexthookerService 经 [bindTexthookerPreferenceReaders]
  // 现读同一个偏好，这里写完即生效，不另推副本。
  bool get galHookFoldProgressiveLines => prefsRepo.galHookFoldProgressiveLines;
  Future<void> setGalHookFoldProgressiveLines(bool value) =>
      prefsRepo.setGalHookFoldProgressiveLines(value);

  // TODO-370: 悬浮字幕透明度（按钮底色 / 文字），0..100 百分比，100=保持现观感。
  int get floatingLyricButtonBgOpacity =>
      prefsRepo.floatingLyricButtonBgOpacity;
  Future<void> setFloatingLyricButtonBgOpacity(int value) =>
      prefsRepo.setFloatingLyricButtonBgOpacity(value);

  int get floatingLyricTextOpacity => prefsRepo.floatingLyricTextOpacity;
  Future<void> setFloatingLyricTextOpacity(int value) =>
      prefsRepo.setFloatingLyricTextOpacity(value);

  // TODO-576: 悬浮字幕/歌词条背景透明度（0..100 百分比），默认 70=更不挡视野。
  int get floatingLyricBgOpacity => prefsRepo.floatingLyricBgOpacity;
  Future<void> setFloatingLyricBgOpacity(int value) =>
      prefsRepo.setFloatingLyricBgOpacity(value);

  // TODO-708 P2: 悬浮字幕圆角半径（dp，0=平台原生观感）+ 宽度（dp，0=平台默认宽）。
  int get floatingLyricCornerRadius => prefsRepo.floatingLyricCornerRadius;
  Future<void> setFloatingLyricCornerRadius(int value) =>
      prefsRepo.setFloatingLyricCornerRadius(value);

  int get floatingLyricWidth => prefsRepo.floatingLyricWidth;
  Future<void> setFloatingLyricWidth(int value) =>
      prefsRepo.setFloatingLyricWidth(value);

  // 悬浮字幕同时显示句数（1..15；0 = 按窗口高度自动）。
  int get floatingLyricVisibleLines => prefsRepo.floatingLyricVisibleLines;
  Future<void> setFloatingLyricVisibleLines(int value) async {
    await prefsRepo.setFloatingLyricVisibleLines(value);
    // 音乐桌面歌词共用这个设置：改完立即按新行数重推（有声书由设置页 resync）。
    _musicLyricsLive?.onSettingsChanged();
  }

  void _setupFloatingDictHandlers() {
    FloatingDictChannel.setEventHandlers(
      onSearch: (String term) async {
        final DictionarySearchResult result = await searchDictionary(
          searchTerm: term,
          searchWithWildcards: false,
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

  bool get updateNeverRemind => prefsRepo.updateNeverRemind;
  Future<void> setUpdateNeverRemind(bool value) =>
      prefsRepo.setUpdateNeverRemind(value);

  bool get updateAutoInstall => prefsRepo.updateAutoInstall;
  Future<void> setUpdateAutoInstall(bool value) =>
      prefsRepo.setUpdateAutoInstall(value);

  /// 安装统计心跳开关（[UsageHeartbeat]），设备本地。
  bool get usageStatsEnabled => prefsRepo.usageStatsEnabled;
  Future<void> setUsageStatsEnabled(bool value) =>
      prefsRepo.setUsageStatsEnabled(value);

  bool get updateBetaChannel => prefsRepo.updateBetaChannel;
  Future<void> setUpdateBetaChannel(bool value) =>
      prefsRepo.setUpdateBetaChannel(value);

  bool get updateDebugChannel => prefsRepo.updateDebugChannel;

  /// 「本版新内容」（首页卡片 / 顶栏入口 / 新内容页）的状态。要知道本机跑的版本
  /// 才能判，所以在主进程 [initialise] 读完 [packageInfo] 后才建；之前（以及没走
  /// 初始化的测试夹具）是 null——不知道版本就不提示。
  WhatsNewController? get whatsNew => _whatsNew;
  WhatsNewController? _whatsNew;
  Future<void> setUpdateDebugChannel(bool value) =>
      prefsRepo.setUpdateDebugChannel(value);

  String get updateCustomProxy => prefsRepo.updateCustomProxy;
  Future<void> setUpdateCustomProxy(String value) async {
    await prefsRepo.setUpdateCustomProxy(value);
    // HttpClient 侧的 findProxy 请求时现读，不用通知；libtorrent 是把值
    // 固化进 session 的，改了就得重新下发。
    _applyEmbeddedTorrentProxy();
  }

  String get networkProxyMode => prefsRepo.networkProxyMode;
  Future<void> setNetworkProxyMode(String value) async {
    await prefsRepo.setNetworkProxyMode(value);
    _applyEmbeddedTorrentProxy();
  }

  /// 是否允许 GitHub 下载走第三方加速镜像（[kGitHubMirrorPrefixes]）。读取端
  /// [gitHubMirrorsEnabledReader] 是请求时现读的闭包，改了不用另行下发。
  bool get gitHubMirrorsEnabled => prefsRepo.gitHubMirrorsEnabled;
  Future<void> setGitHubMirrorsEnabled(bool value) =>
      prefsRepo.setGitHubMirrorsEnabled(value);

  String get networkProxyUsername => prefsRepo.networkProxyUsername;
  Future<void> setNetworkProxyUsername(String value) async {
    await prefsRepo.setNetworkProxyUsername(value);
  }

  String get networkProxyPassword => prefsRepo.networkProxyPassword;
  Future<void> setNetworkProxyPassword(String value) async {
    await prefsRepo.setNetworkProxyPassword(value);
  }

  String get updateDownloadSource => prefsRepo.updateDownloadSource;
  Future<void> setUpdateDownloadSource(String value) =>
      prefsRepo.setUpdateDownloadSource(value);

  /// P2P（torrent）传输的代理档位：direct（默认）/ proxy / mixed。
  String get p2pProxyMode => prefsRepo.p2pProxyMode;
  Future<void> setP2pProxyMode(String mode) async {
    await prefsRepo.setP2pProxyMode(mode);
    _applyEmbeddedTorrentProxy();
  }

  /// 把「P2P 该不该走代理、走哪个、哪一档」下发给内置引擎（宿主不存在则
  /// no-op；宿主建好时 [_applyEmbeddedTorrentLimits] 会再调一次）。
  void _applyEmbeddedTorrentProxy() {
    final EmbeddedTorrentHostClient? host = _embeddedTorrentHost;
    if (host == null) return;
    final String mode = prefsRepo.p2pProxyMode;
    host.post(
      'applyProxy',
      host.applyProxy(
        resolveP2pProxyHostPort(enabled: mode != 'direct'),
        mixed: mode == 'mixed',
      ),
    );
  }

  /// 外部 mokuro CLI 可执行路径（漫画 OCR 后备；空串=未设，退回 env/PATH 探测）。
  String get mangaExternalMokuroPath => prefsRepo.mangaExternalMokuroPath;
  Future<void> setMangaExternalMokuroPath(String value) =>
      prefsRepo.setMangaExternalMokuroPath(value);

  int get mangaOcrParallelTasks => prefsRepo.mangaOcrParallelTasks;
  Future<void> setMangaOcrParallelTasks(int value) =>
      prefsRepo.setMangaOcrParallelTasks(value);

  bool get mangaOcrIgnoreFurigana => prefsRepo.mangaOcrIgnoreFurigana;
  Future<void> setMangaOcrIgnoreFurigana(bool value) =>
      prefsRepo.setMangaOcrIgnoreFurigana(value);

  String get mangaOcrAiMode => prefsRepo.mangaOcrAiMode;
  Future<void> setMangaOcrAiMode(String value) =>
      prefsRepo.setMangaOcrAiMode(value);
  String get mangaOcrLocalModel => prefsRepo.mangaOcrLocalModel;
  Future<void> setMangaOcrLocalModel(String value) =>
      prefsRepo.setMangaOcrLocalModel(value);

  String get mangaOcrPairedHostModel => prefsRepo.mangaOcrPairedHostModel;
  Future<void> setMangaOcrPairedHostModel(String value) =>
      prefsRepo.setMangaOcrPairedHostModel(value);

  String get mangaOcrEnginePreference => prefsRepo.mangaOcrEnginePreference;
  Future<void> setMangaOcrEnginePreference(String value) =>
      prefsRepo.setMangaOcrEnginePreference(value);

  String get mangaOcrLensLanguage => prefsRepo.mangaOcrLensLanguage;
  Future<void> setMangaOcrLensLanguage(String value) =>
      prefsRepo.setMangaOcrLensLanguage(value);

  String get asrTranscribeLanguage => prefsRepo.asrTranscribeLanguage;
  Future<void> setAsrTranscribeLanguage(String value) =>
      prefsRepo.setAsrTranscribeLanguage(value);

  String get lookupImeLanguage => prefsRepo.lookupImeLanguage;
  Future<void> setLookupImeLanguage(String value) =>
      prefsRepo.setLookupImeLanguage(value);

  /// 当前真正生效的查词输入法语言；未设置或偏好还没就绪时为 null。
  ///
  /// 偏好未就绪时返回 null 而不是抛：弹窗词典与悬浮词典是另外两个 entry point，
  /// 它们的页面会在偏好加载完成前先 build 一帧（裸读 prefsRepo 会 null check 抛，
  /// 把整页 build 带崩）。没提示只是少一次输入法切换，不该让页面渲染不出来。
  String? get effectiveLookupImeLanguage {
    if (!isPreferencesReady) return null;
    final String tag = prefsRepo.lookupImeLanguage;
    return tag.isEmpty ? null : tag;
  }

  /// 查词输入框希望输入法切到哪种语言（Android `EditorInfo.hintLocales`）。
  List<Locale>? get lookupImeHintLocales =>
      lookupImeHintLocalesOf(effectiveLookupImeLanguage);

  String get mangaSpreadPreference => prefsRepo.mangaSpreadPreference;
  Future<void> setMangaSpreadPreference(String value) =>
      prefsRepo.setMangaSpreadPreference(value);

  String get mangaReadingDirection => prefsRepo.mangaReadingDirection;
  Future<void> setMangaReadingDirection(String value) =>
      prefsRepo.setMangaReadingDirection(value);

  int get mangaZoomPercent => prefsRepo.mangaZoomPercent;
  Future<void> setMangaZoomPercent(int value) =>
      prefsRepo.setMangaZoomPercent(value);

  /// 在线漫画封面磁盘缓存保留天数（BUG-2450）。manager 已建时同步改到缓存实例，
  /// 不必重启；未建时下次懒建从偏好读。
  int get mangaCoverCacheMaxAgeDays => prefsRepo.mangaCoverCacheMaxAgeDays;
  Future<void> setMangaCoverCacheMaxAgeDays(int value) async {
    await prefsRepo.setMangaCoverCacheMaxAgeDays(value);
    _mihonManager?.coverCache.maxAge = Duration(
      days: prefsRepo.mangaCoverCacheMaxAgeDays,
    );
    _animeMihonManager?.coverCache.maxAge = Duration(
      days: prefsRepo.mangaCoverCacheMaxAgeDays,
    );
  }

  int get mangaZoomSensitivity => prefsRepo.mangaZoomSensitivity;
  Future<void> setMangaZoomSensitivity(int value) =>
      prefsRepo.setMangaZoomSensitivity(value);

  String get mangaPageAnimation => prefsRepo.mangaPageAnimation;
  Future<void> setMangaPageAnimation(String value) =>
      prefsRepo.setMangaPageAnimation(value);

  String get mangaPageAnimationSpeed => prefsRepo.mangaPageAnimationSpeed;
  Future<void> setMangaPageAnimationSpeed(String value) =>
      prefsRepo.setMangaPageAnimationSpeed(value);

  bool get mangaPageTurnFollowDrag => prefsRepo.mangaPageTurnFollowDrag;
  Future<void> setMangaPageTurnFollowDrag(bool value) =>
      prefsRepo.setMangaPageTurnFollowDrag(value);

  double get mangaSwipePageTurnSensitivity =>
      prefsRepo.mangaSwipePageTurnSensitivity;
  Future<void> setMangaSwipePageTurnSensitivity(double value) =>
      prefsRepo.setMangaSwipePageTurnSensitivity(value);

  bool get mangaReverseArrowPageTurn => prefsRepo.mangaReverseArrowPageTurn;
  Future<void> setMangaReverseArrowPageTurn(bool value) =>
      prefsRepo.setMangaReverseArrowPageTurn(value);

  bool get mangaVolumeKeyPaging => prefsRepo.mangaVolumeKeyPaging;
  Future<void> setMangaVolumeKeyPaging(bool value) =>
      prefsRepo.setMangaVolumeKeyPaging(value);

  bool get mangaChromeFloating => prefsRepo.mangaChromeFloating;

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
  Future<void> setMangaChromeFloating(bool value) =>
      prefsRepo.setMangaChromeFloating(value);

  bool get mangaTapZonePaging => prefsRepo.mangaTapZonePaging;
  Future<void> setMangaTapZonePaging(bool value) =>
      prefsRepo.setMangaTapZonePaging(value);

  bool get mangaPanelNavigation =>
      _prefsRepo?.mangaPanelNavigation ?? kMangaPanelNavigationDefault;
  Future<void> setMangaPanelNavigation(bool value) =>
      prefsRepo.setMangaPanelNavigation(value);

  bool get mangaPanelNavigationEnabled => mangaPanelNavigation;

  /// 一键制卡默认裁到所在分镜。弹窗 / 悬浮词典 entry point 不经 `initialise()`，
  /// `_prefsRepo` 可能为空，回落到同一个默认值常量。
  bool get mangaMiningCropToPanel =>
      _prefsRepo?.mangaMiningCropToPanel ?? kMangaMiningCropToPanelDefault;
  Future<void> setMangaMiningCropToPanel(bool value) =>
      prefsRepo.setMangaMiningCropToPanel(value);
  Future<void> setMangaPanelNavigationEnabled(bool value) =>
      setMangaPanelNavigation(value);

  // 下面四个在漫画页 build 路径上被读（`_loadLocalPayload`），而弹窗词典与悬浮查词
  // 是不经 `initialise()` 的 entry point，那里 `_prefsRepo` 恒 null——裸 `prefsRepo`
  // （即 `_prefsRepo!`）会让整页 build 抛。与 `moduleEnabled` / `mineToServerEnabled`
  // 同律：偏好未就绪时回落到与 repo 侧逐字一致的默认值。
  String get mangaTapZoneLayout =>
      _prefsRepo?.mangaTapZoneLayout ?? kMangaTapZoneLayoutDefault;
  Future<void> setMangaTapZoneLayout(String value) =>
      prefsRepo.setMangaTapZoneLayout(value);

  String get mangaBackground =>
      _prefsRepo?.mangaBackground ?? kMangaBackgroundDefault;
  Future<void> setMangaBackground(String value) =>
      prefsRepo.setMangaBackground(value);

  int get mangaSpreadOffset =>
      _prefsRepo?.mangaSpreadOffset ?? kMangaSpreadOffsetDefault;
  Future<void> setMangaSpreadOffset(int value) =>
      prefsRepo.setMangaSpreadOffset(value);

  bool get mangaWidePageSolo =>
      _prefsRepo?.mangaWidePageSolo ?? kMangaWidePageSoloDefault;
  Future<void> setMangaWidePageSolo(bool value) =>
      prefsRepo.setMangaWidePageSolo(value);

  String get mangaResumeTarget =>
      _prefsRepo?.mangaResumeTarget ?? kMangaResumeTargetDefault;
  Future<void> setMangaResumeTarget(String value) =>
      prefsRepo.setMangaResumeTarget(value);

  bool get mangaChapterListNewestFirst =>
      _prefsRepo?.mangaChapterListNewestFirst ?? true;
  Future<void> setMangaChapterListNewestFirst(bool value) =>
      prefsRepo.setMangaChapterListNewestFirst(value);

  MangaReaderPreferences get mangaReaderPreferences =>
      _prefsRepo?.mangaReaderPreferences ?? const MangaReaderPreferences();

  Future<void> setMangaReaderPreferences(MangaReaderPreferences value) =>
      prefsRepo.setMangaReaderPreferences(value);

  /// 漫画「在线目录」站点根 URL（O1 mokuro.moe 目录源；空值由 client 归一回默认）。
  String get mangaOnlineCatalogBaseUrl => prefsRepo.mangaOnlineCatalogBaseUrl;
  Future<void> setMangaOnlineCatalogBaseUrl(String value) =>
      prefsRepo.setMangaOnlineCatalogBaseUrl(value);

  bool get mangaOnlineCatalogEnabled => prefsRepo.mangaOnlineCatalogEnabled;
  Future<void> setMangaOnlineCatalogEnabled(bool value) =>
      prefsRepo.setMangaOnlineCatalogEnabled(value);

  /// 作品页「完成后自动识别」chip 的持久值；单章 / 整部入队都读它作 `auto_ocr`。
  bool get mangaDownloadAutoOcr => prefsRepo.mangaDownloadAutoOcr;
  Future<void> setMangaDownloadAutoOcr(bool value) =>
      prefsRepo.setMangaDownloadAutoOcr(value);

  // TODO-1024 / BUG-479：更新检查结果缓存（缓存优先 + 后台静默刷新）。
  UpdateCheckCacheEntry? get updateCheckCache => prefsRepo.updateCheckCache;
  Future<void> setUpdateCheckCache(UpdateCheckCacheEntry entry) =>
      prefsRepo.setUpdateCheckCache(entry);

  // ── low memory mode (side effect stays here) ─────────────────────────

  bool get lowMemoryMode => prefsRepo.lowMemoryMode;

  Future<void> setLowMemoryMode(bool v) async {
    await prefsRepo.setPref('low_memory_mode', v);
    _applyMemoryPolicy();
    notifyListeners();
  }

  void _applyMemoryPolicy() {
    final imageCache = PaintingBinding.instance.imageCache;
    if (lowMemoryMode) {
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
    final String slots = lowMemoryMode ? 'disabled' : 'enabled';
    videoDiag(
      VideoDiagCategory.memory,
      VideoDiagLevel.info,
      'policy low-memory=$lowMemoryMode '
      'imageCache=${imageCache.maximumSize}/'
      '${imageCache.maximumSizeBytes >> 20}MB '
      'warm-slot=$slots parked-realms=$slots',
    );
  }
}

/// 批量 YouTube 制卡的流解析器（进程级：TTL 缓存跨 mineImmersion 调用共享，一场「生成全部」
/// 同一视频只解析一次流）。放 top-level 而非实例字段，是因 [_AppModelRemoteLookupService]
/// 是 const 构造，无法挂非 const 的可变缓存字段。
final YoutubeClipMiner _youtubeClipMiner = YoutubeClipMiner();

/// 同上，bilibili 那条的流解析器（同样是进程级 TTL 缓存）。
final BilibiliClipMiner _bilibiliClipMiner = BilibiliClipMiner();

/// TODO-1303：把一次 [MineOutcome] 映射成 [RemoteMineResult]，并**把失败写进错误日志**。
/// 远端挖词（浏览器扩展）此前只回结果名、失败既不回传原因也不记日志 → 「制卡失败报成功 +
/// 诊断黑洞」。这里复用 app 内同一 [logMineFailure]（写 error+stack 进 [ErrorLogService]、
/// 返回简短本地化文案）与 [MineOutcome.audioWarning]（部分成功：卡建了但单词音频落空）语义，
/// 让远端与应用内的失败处理走同一条真相路径。
RemoteMineResult remoteMineResultFromOutcome(MineOutcome outcome) {
  switch (outcome.result) {
    case MineResult.error:
      // logMineFailure：把完整诊断写进错误日志（用户可查/可导出），返回简短本地化文案。
      final String reason = logMineFailure(outcome);
      // 落卡阶段的失败（AnkiConnect 不可达 / 牌组·笔记类型缺失等）是环境问题，与这一项本身无关：
      // 显式标 transient，扩展据此不计该项尝试次数——否则 AnkiConnect 没开时连点几次生成，
      // 整条待生成队列都会被移进失败分组。
      return RemoteMineResult(
        result: outcome.result.name,
        message: reason,
        detail: outcome.errorDetail,
        errorKind: RemoteMineErrorKind.transient,
        errorCode: outcome.errorCode,
      );
    case MineResult.success:
      final String? warn = outcome.audioWarning;
      // 部分成功：卡建好了但单词远程音频落空 → 回传警告让扩展区分「真成功 / 没音频」。
      // BUG-1549：实际落卡的牌组名一并回传，供互联客户端的成功 toast 显示。
      return RemoteMineResult(
        result: outcome.result.name,
        message: warn != null && warn.isNotEmpty ? warn : null,
        deckName: outcome.deckName,
      );
    case MineResult.duplicate:
    case MineResult.notConfigured:
    // 主机端落卡用本机原始仓库（不套待发队列），不会产生 queued；列出只为穷尽。
    case MineResult.queued:
      return RemoteMineResult(result: outcome.result.name);
  }
}

/// TODO-1303：远端制卡在**未产出 [MineOutcome]** 就失败（引擎中止：缺音频/空壳卡；
/// YouTube 流解析超时；零长度窗）时的错误结果。把原因写进 [ErrorLogService]（不再只
/// `debugPrint` 进黑洞）并回带诊断。[reason]=给用户的简短文案，[detail]=技术细节。
RemoteMineResult remoteMineError(
  String source,
  String reason, {
  String? detail,
  Object? error,
  StackTrace? stackTrace,
  RemoteMineErrorKind errorKind = RemoteMineErrorKind.transient,
  bool mediaUnavailable = false,
}) {
  ErrorLogService.instance.log(source, error ?? detail ?? reason, stackTrace);
  return RemoteMineResult(
    result: MineResult.error.name,
    message: reason,
    detail: detail,
    errorKind: errorKind,
    mediaUnavailable: mediaUnavailable,
  );
}

/// EMI05fe8RJ：YouTube 制卡解析失败的分型。全部 client 都明确回答「视频放不了」（需购买 /
/// 已删除 / 不可用）是永久失败——扩展据此把该项移出待生成队列，不再每次生成都重跑 5 个
/// client 的网络请求；其余（网络、超时、判 bot、限流）按可重试。
RemoteMineErrorKind youtubeMineResolveErrorKind(Object error) =>
    error is YoutubeManifestException && error.isPermanentlyUnavailable
    ? RemoteMineErrorKind.permanent
    : RemoteMineErrorKind.transient;

/// 浏览器扩展 YouTube 制卡中止时回给扩展 toast 的那句话。
///
/// 反馈 vhW6OpRy2H：原样回的是 `YouTube 制卡失败：required audio missing
/// (HandshakeException: Connection terminated during handshake)`——扩展照样弹出来了，
/// 但普通用户读不出这是「app 连不上 YouTube 的视频服务器」，更不知道该去查代理。
/// 中止根因是网络类失败（[isRemoteFetchNetworkFailure]）时先说人话、指出能做什么，
/// 技术原因仍附在后面供排查；其它中止原因（缺 ffmpeg 等）保持原样。
String youtubeMineAbortMessage(String? abortReason) {
  final String reason = abortReason ?? '媒体抽取失败';
  if (abortReason != null && isRemoteFetchNetworkFailure(abortReason)) {
    return 'YouTube 制卡失败：Fushi 连不上 YouTube 的视频服务器，取不到句子音频'
        '（网络或代理问题）。请在 Fushi 设置的网络代理里配置能访问 YouTube 的代理后重试。'
        '\n原因：$reason';
  }
  return 'YouTube 制卡失败：$reason';
}

/// 内置引擎会话的 resume 落盘口（[EmbeddedTorrentHostClient.saveResumeSnapshot] 的形状）。
typedef EmbeddedResumeSnapshotSaver =
    Future<int?> Function(Set<String>? keepIds, {bool force});

/// 「某一代要下载流水线运行时」的登记项：那一代、它开始时的偏好仓库、它的启动 / 重建队列。
final class _VideoDownloadPipelineLaunch {
  _VideoDownloadPipelineLaunch(this.session, this.prefs)
    : lane = SessionLane(session);

  final DatabaseSession session;
  final PreferencesRepository prefs;
  final SessionLane lane;
}

class _AppModelRemoteLookupService
    implements
        FushiRemoteLookupService,
        FushiRemoteAudioListService,
        FushiRemoteTimedPopupLookupService,
        FushiRemoteLanguageLookupService,
        FushiRemoteRubyLookupService,
        FushiRemoteFilteredLookupService,
        FushiRemoteMiningService,
        FushiRemoteMiningTargetService,
        FushiRemoteDuplicatePolicyService,
        FushiRemoteSourceNoteService,
        FushiRemoteHistoryService {
  const _AppModelRemoteLookupService(this._appModel, [this._view]);

  final AppModel _appModel;

  /// 反馈 biLEesNqWb：浏览器扩展所选的非激活配置的只读设置视图；null = 按 App 当前
  /// 生效的设置（互联对端 / 未选配置的扩展请求，行为与引入前一致）。
  final ProfileSettingsView? _view;

  /// 替对端 / 扩展制卡、查重、读写出处笔记、在 Anki 中打开用的仓库。
  BaseAnkiRepository get _miningRepository {
    final ProfileSettingsView? view = _view;
    return view == null
        ? _appModel.hostMiningAnkiRepository
        : _appModel.hostMiningRepositoryForView(view);
  }

  // 制卡媒体偏好：有视图读视图，否则走 AppModel 的公开 getter（测试替身覆写的面）。
  MiningAnimatedFormat get _videoMiningAnimatedFormat =>
      _view?.prefs.videoMiningAnimatedFormat ??
      _appModel.videoMiningAnimatedFormat;
  int get _miningImageQuality =>
      _view?.prefs.miningImageQuality ?? _appModel.miningImageQuality;
  int get _miningAudioQuality =>
      _view?.prefs.miningAudioQuality ?? _appModel.miningAudioQuality;
  VideoMiningImageMode get _videoMiningImageMode =>
      _view?.prefs.videoMiningImageMode ?? _appModel.videoMiningImageMode;
  MiningStillFormat get _videoMiningStillFormat =>
      _view?.prefs.videoMiningStillFormat ?? _appModel.videoMiningStillFormat;
  MiningClipFormat get _videoMiningClipFormat =>
      _view?.prefs.videoMiningClipFormat ?? _appModel.videoMiningClipFormat;

  @override
  Future<RemoteMineResult> mineEntry({
    required Map<String, String> fields,
    required String sentence,
  }) async {
    // BUG-2190：扩展弹窗与 app 内同一份 popup.js、同样把外字登记进 fields.dictionaryMedia
    // 并渲染成 <img src="fushi_dict_N.ext">；app 内制卡入口（dictionary_popup_webview /
    // overlay_bridge_handlers）制卡前都先把字节落进 Anki 媒体缓存，远程这条路此前漏了
    // 这一步 → repo 读不到缓存 → 外字永远退化成 alt 文本。与本地入口同一步骤。
    await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
    // 替对端制卡：遵守本机挖词目标（目标 = Fushi 复习时落复习，不写 Anki）。
    final BaseAnkiRepository repo = _miningRepository;
    final MineOutcome outcome = await repo.mineEntry(
      rawPayloadJson: jsonEncode(fields),
      context: AnkiMiningContext(sentence: sentence),
    );
    // TODO-1303：回带诊断 + 失败写错误日志（单一真相：remoteMineResultFromOutcome）。
    return remoteMineResultFromOutcome(outcome);
  }

  @override
  Future<RemoteMineResult> mineForwarded(ForwardedMinePayload payload) async {
    try {
      return await _withForwardedMiningContext<RemoteMineResult>(
        payload,
        (
          BaseAnkiRepository repo,
          String raw,
          AnkiMiningContext context,
        ) async => remoteMineResultFromOutcome(
          await repo.mineEntry(rawPayloadJson: raw, context: context),
        ),
      );
    } catch (e, st) {
      return remoteMineError(
        'Anki.mineForwarded',
        '服务端制卡失败',
        detail: '$e',
        error: e,
        stackTrace: st,
      );
    }
  }

  // ── §4.8「保存到」：手机挑本机的落点（[HostRemoteMiningTargets]）。只对互联对端生效：按浏览器扩展所选
  // 配置处理的请求（[_view] 非 null）不认 `target`，照旧落那份配置的挖词目标。

  @override
  Future<Map<String, Object?>> miningTargets() =>
      _appModel.hostRemoteMiningTargets.targets();

  @override
  Future<RemoteMineLanding> mineEntryTo({
    required Map<String, String> fields,
    required String sentence,
    RemoteMiningTarget? target,
  }) async {
    if (_view != null) {
      return RemoteMineLanding(
        await mineEntry(fields: fields, sentence: sentence),
      );
    }
    // BUG-2190：外字字节先落缓存（同 [mineEntry]）。
    await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
    return _appModel.hostRemoteMiningTargets.mine(
      target,
      rawPayloadJson: jsonEncode(fields),
      context: AnkiMiningContext(sentence: sentence),
    );
  }

  @override
  Future<RemoteMineLanding> mineForwardedTo(
    ForwardedMinePayload payload, {
    RemoteMiningTarget? target,
  }) async {
    if (_view != null) return RemoteMineLanding(await mineForwarded(payload));
    try {
      return await withMaterializedMiningContext<RemoteMineLanding>(
        payload,
        (String raw, AnkiMiningContext context) => _appModel
            .hostRemoteMiningTargets
            .mine(target, rawPayloadJson: raw, context: context),
        // 同 [_withForwardedMiningContext]：客户端搬不来字节的插图由本机词典补齐。
        writeHostDictionaryMedia: writeDictionaryMediaCache,
      );
    } catch (e, st) {
      return RemoteMineLanding(
        remoteMineError(
          'Anki.mineForwarded',
          '服务端制卡失败',
          detail: '$e',
          error: e,
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<bool> isDuplicateIn({
    required String expression,
    required String reading,
    RemoteMiningTarget? target,
  }) {
    if (_view != null) {
      return isDuplicate(expression: expression, reading: reading);
    }
    return _appModel.hostRemoteMiningTargets.isDuplicate(
      target,
      expression: expression,
      reading: reading,
    );
  }

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) =>
      _miningRepository.readSourceNote(sourceId);

  @override
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
  }) => _miningRepository.patchSourceNote(original: original, fields: fields);

  @override
  Future<Map<String, String>> prepareForwardedSourceNote(
    ForwardedMinePayload payload,
  ) => _withForwardedMiningContext<Map<String, String>>(
    payload,
    (BaseAnkiRepository repo, String raw, AnkiMiningContext context) =>
        repo.prepareSourceNoteFields(rawPayloadJson: raw, context: context),
  );

  /// 互联「制卡到服务端」：客户端已把未渲染的 rawPayloadJson + context 文本 + 全部本地
  /// 媒体字节发来。还原成本机文件后走与 app 内本地制卡**完全同一**的 repo.mineEntry
  /// 渲染链路（服务端用自己的字段映射/牌组）。
  Future<T> _withForwardedMiningContext<T>(
    ForwardedMinePayload payload,
    Future<T> Function(
      BaseAnkiRepository repo,
      String raw,
      AnkiMiningContext context,
    )
    action,
  ) {
    final BaseAnkiRepository repo = _miningRepository;
    return withMaterializedMiningContext<T>(
      payload,
      (String raw, AnkiMiningContext context) => action(repo, raw, context),
      // 瘦客户端经本机查词时词典只在本机：客户端搬不来字节的插图由本机词典补齐，
      // 与 /api/mine（[mineEntry]）同一步骤（反馈 PDgaHL5qmj）。
      writeHostDictionaryMedia: writeDictionaryMediaCache,
    );
  }

  // ── 互联 Lapis 客制化：客户端（手机等）经互联读写本机 Anki 的 note type。
  // 有意用**裸**本机平台仓库（主机自己的 AnkiConnect），不跟挖词目标走：这是对端在
  // 配置主机的 Anki 本身，挖词目标是 Fushi 复习时 SRS 层会把它们一律降级成不支持。
  // 后端不支持时按 BaseAnkiRepository 的降级契约回 null/false（不抛）。

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async {
    final BaseAnkiRepository repo = _appModel.platformServices
        .createAnkiRepository();
    if (!repo.supportsNoteTypeEditing) return null;
    return repo.readNoteTypeDefinition(modelName);
  }

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async {
    final BaseAnkiRepository repo = _appModel.platformServices
        .createAnkiRepository();
    if (!repo.supportsNoteTypeEditing) return false;
    return repo.updateNoteTypeStyling(modelName, css);
  }

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async {
    final BaseAnkiRepository repo = _appModel.platformServices
        .createAnkiRepository();
    if (!repo.supportsNoteTypeEditing) return false;
    return repo.updateNoteTypeTemplates(modelName, templates);
  }

  // ── 互联媒体存储优化：客户端（手机）经互联对本机 collection.media 去重。
  // 与上面同语义地用**本机**平台仓库；后端不支持时按 BaseAnkiRepository 的
  // 降级契约回 false/null（不抛）。

  @override
  Future<bool> probeMediaMaintenance() async {
    final BaseAnkiRepository repo = _appModel.platformServices
        .createAnkiRepository();
    return repo.probeMediaMaintenance();
  }

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({bool dryRun = true}) async {
    final BaseAnkiRepository repo = _appModel.platformServices
        .createAnkiRepository();
    if (!repo.supportsMediaMaintenance) return null;
    // 走本机 runner 而不是裸 repo：改写与删除真实发生在**这台机器**上，
    // 审计 journal 与「上次去重时刻」就该落在这里。客户端只发起、只看结果。
    return AnkiMediaDedupRunner(repo).runNow(dryRun: dryRun);
  }

  @override
  Future<bool> isDuplicate({
    required String expression,
    required String reading,
  }) async {
    // TODO-1176：与 app 内 dictionary_page_mixin.checkDuplicate 走同一 repo.isDuplicate
    // 路径（AnkiConnect findNotes / AnkiDroid findDuplicateNotes），repo 内部已 fail-soft。
    // 按视图处理、挖词目标 = Fushi 复习时查的是那份配置的复习（[AppModel.hostMiningRepositoryForView]）。
    final BaseAnkiRepository repo = _miningRepository;
    return repo.isDuplicate(expression, reading);
  }

  /// 反馈 E0sdqm4h-F：与 app 内点 ✓ 同一判据（[ankiMinedTapMinesNewDirectly]），按视图读
  /// 那份配置的设置。读不到时回 false（扩展照旧弹「新增为重复卡 / 取消」）。
  @override
  Future<bool> allowsDuplicates() async {
    try {
      return await ankiMinedTapMinesNewDirectly(_miningRepository);
    } catch (e, st) {
      ErrorLogService.instance.log('RemoteMining.allowsDuplicates', e, st);
      return false;
    }
  }

  @override
  Future<AnkiOpenWordOutcome> openWordInAnki({
    required String expression,
    required String reading,
  }) async {
    // Issue #1409：与 app 内 openInAnki 桥（_handleOpenInAnkiBridge）同一
    // repo.openWordInAnki；抛出一律按 failed（弹窗提示打不开，绝不静默）。
    try {
      final BaseAnkiRepository repo = _miningRepository;
      return await repo.openWordInAnki(expression, reading);
    } catch (e, st) {
      ErrorLogService.instance.log('Anki.openWordInAnki.extension', e, st);
      return AnkiOpenWordOutcome.failed;
    }
  }

  @override
  Future<RemoteMineResult> mineImmersion(ImmersionMinePayload payload) async {
    final ProfileSettingsView? view = _view;
    if (view == null) return _mineImmersion(payload);
    // 动图「只播一次」由引擎 IO 层经进程级读取器取偏好；按视图制卡时用 zone 值把视图里的
    // 那一项带下去（[kMiningAnimatedPlayOnceZoneKey]），不改进程级读取器。
    return runZoned(
      () => _mineImmersion(payload),
      zoneValues: <Object, Object>{
        kMiningAnimatedPlayOnceZoneKey: view.prefs.miningAnimatedPlayOnce,
      },
    );
  }

  Future<RemoteMineResult> _mineImmersion(ImmersionMinePayload payload) async {
    // BUG-2190：同 [mineEntry]——外字字节先落缓存，三条沉浸分支最终都走 repo 渲染。
    await writeDictionaryMediaCache(payload.fields['dictionaryMedia'] ?? '');
    final BaseAnkiRepository repo = _miningRepository;
    // 远端制卡（浏览器扩展的 YouTube / Netflix）语义上就是视频制卡，读同一条动图格式
    // 偏好。BUG-1330：这里过去既不传 format 给 resolve、也不传 animatedFormat 给引擎，
    // 用户拍板的 AVIF 默认在扩展这条链路上完全没落地（恒出 GIF）。
    final MiningAnimatedFormat animatedFormat = _videoMiningAnimatedFormat;
    final MiningMediaCompression compression = MiningMediaCompression.resolve(
      imageTier: _miningImageQuality,
      audioTier: _miningAudioQuality,
      // 顶格档的动图参数随格式变（AVIF 24fps/1440px、GIF/WebP 12fps/960px）。format 与
      // 下面透传给编码侧的格式**必须是同一个值**：只传其一就是「格式与参数不成对」——
      // 把 AVIF 的顶格档参数喂给 GIF 编码器正是 BUG-1039。
      format: animatedFormat,
    );
    // 优先级 0（YouTube，非 DRM）：有 videoId + 视频时间窗 → 从真实视频流精确裁，不录屏/不回放。
    // 复用应用内播放器已验证的引擎（mediaSource=挖矿流，audioSource=分离音频流或 null）。
    if (payload.youtubeVideoId != null &&
        payload.clipStartMs != null &&
        payload.clipEndMs != null) {
      // 零/负长度窗（字幕时间异常）→ 直接失败，不出无声/无 GIF 的静帧卡：服务端 YouTube 路径无
      // stillFallback，且 requireAudio 在 hasRange=false 时不会中止 → 否则静默降级成坏卡。
      if (payload.clipEndMs! <= payload.clipStartMs!) {
        return remoteMineError(
          'Anki.mineImmersion.youtube',
          'YouTube 字幕时间窗无效（零/负长度），未制卡',
          detail:
              'clip window <= 0 '
              '(${payload.clipStartMs}..${payload.clipEndMs})',
          // 同一请求重发仍是同一个无效时间窗。
          errorKind: RemoteMineErrorKind.permanent,
        );
      }
      final YoutubeClipRequest yt;
      try {
        yt = await _youtubeClipMiner.buildRequest(
          videoId: payload.youtubeVideoId!,
          startMs: payload.clipStartMs!,
          endMs: payload.clipEndMs!,
          fields: payload.fields,
          sentence: payload.sentence,
          cueSentence: payload.cueSentence,
          documentTitle: payload.documentTitle,
        );
      } catch (e, st) {
        // resolveYoutubeSource 会抛 TimeoutException / 视频不可用等；两个 server 的 /api/mine
        // 只 catch FormatException，这里不兜住会 500 整张卡。收敛成干净的 MineResult.error。
        // TODO-1303：不再只 debugPrint 进黑洞——写进错误日志并回带诊断。
        return remoteMineError(
          'Anki.mineImmersion.youtube',
          'YouTube 视频流解析失败，未制卡',
          detail: 'resolve failed: $e',
          error: e,
          stackTrace: st,
          errorKind: youtubeMineResolveErrorKind(e),
          mediaUnavailable: true,
        );
      }
      final ImmersionMiningResult ytRes = await ImmersionMiningEngine().mine(
        ImmersionMiningRequest(
          fields: yt.fields,
          mediaSource: yt.mediaSource,
          audioSource: yt.audioSource,
          clipStartMs: yt.clipStartMs,
          clipEndMs: yt.clipEndMs,
          sentence: yt.sentence,
          cueSentence: yt.cueSentence,
          documentTitle: yt.documentTitle ?? 'YouTube',
          source: AnkiMiningSource.video,
          // YouTube 有音频源 → 缺音频即失败（与应用内一致），不出无声卡。
          requireAudio: true,
          // 与上面 resolve 的 format 同值：引擎按它选编码器 + 输出扩展名 + 降级链。
          animatedFormat: animatedFormat,
          // TODO-2519(2a)：动图 vs 静态帧偏好与格式偏好同源同链路，过去只透传了格式，
          // 用户选「字幕开头截图 / 制卡时截图」在 YouTube 这条路上恒被吞成动图。
          // 服务端路径无 stillFallback（拿不到当前解码帧），两种静态模式都落到引擎的
          // tryStartFrame（immersion_mining_engine.dart:311-318 的排列本就互为兜底）
          // → 静态模式根本不进 extractAnimatedClipWithFallback，不存在 BUG-1039 那种
          // 「格式与编码参数不成对」的风险：静态帧压根不吃 gifFps/gifWidth。
          imageMode: _videoMiningImageMode,
          // 静图编码格式（默认 JPG）：服务端路径的两种静态档都落到引擎
          // tryStartFrame，抽帧按它选编码器与扩展名，失败退回 JPG。
          stillFormat: _videoMiningStillFormat,
          // 音画同步片段格式：远端画面流 + 本地裁好的句子音频合成一个片段。
          clipFormat: _videoMiningClipFormat,
        ),
        compression: compression,
        tempDir: scratchSessionDirectory().path,
        repo: repo,
        // GIF/音频抽取失败摘要写日志，便于排查「没 gif / 只有图片」。
        // TODO-1303：GIF/音频抽取摘要进诊断日志（可导出、不计入用户错误计数）。
        onFailure: (String s) => ErrorLogService.instance.logDiagnostic(
          'Anki.mineImmersion.youtube.extract',
          s,
        ),
      );
      if (ytRes.aborted) {
        return remoteMineError(
          'Anki.mineImmersion.youtube',
          youtubeMineAbortMessage(ytRes.abortReason),
          detail: ytRes.abortReason,
          mediaUnavailable: true,
        );
      }
      return remoteMineResultFromOutcome(ytRes.outcome! as MineOutcome);
    }
    // 优先级 0'（通用可裁流，目前 bilibili）：非 DRM 站点，句子音频从**原始音轨**按时间窗裁，
    // 不录屏、不录音、不回放。与上面 YouTube 那条同一范式，两点不同都已实测：
    //   · 封面不从流里抽——扩展已经在页面里取到了**当前解码帧**（原始分辨率、无弹幕/UI/字幕层，
    //     见 `frame-capture.js`），比服务端再解析一路视频轨更准（那还会撞上「未登录只拿得到
    //     480P 视频轨」），所以这里 mediaSource 留空，只解析音轨。
    //   · 不需要 range 物化（那是 googlevideo 限速的专属绕行），见
    //     `audioSourceNeedsRangeMaterialization`。
    //
    // 番剧（PGC，`/bangumi/play/ep<id>`）与稿件同一范式，只是**音轨直链由扩展在页面主世界里
    // 解析**后随请求回传：番剧的 `pgc/player/web/playurl` 大会员内容必须带 SESSDATA，服务端是
    // 匿名请求拿不到（扩展侧 `fushiResolveBilibiliPgcPlayurl` 有 CORS 实测）。解析不到时扩展连
    // kind 都不发 → 根本进不到这个分支，行为与改动前逐字一致（照常出卡，无句子音频）。
    final bool isBilibiliPgc =
        payload.clipSourceKind == 'bilibili-pgc' &&
        payload.clipSourcePlayurlBody != null;
    // 反馈 Atbl_kOuZK：稿件的 playurl 也由扩展在页面主世界里取回（带用户自己的会话，
    // 服务端匿名请求会被 B 站风控 HTTP 412）。带了响应体就只挑流、不发网络请求；没带
    // （旧扩展 / 页面里没取到）才由服务端自己解析。
    final bool usePagePlayurl =
        isBilibiliPgc ||
        (payload.clipSourceKind == 'bilibili' &&
            payload.clipSourcePlayurlBody != null);
    if ((payload.clipSourceKind == 'bilibili' || isBilibiliPgc) &&
        payload.clipSourceId != null &&
        payload.clipStartMs != null &&
        payload.clipEndMs != null) {
      // 片段模式（videoClip，默认）在这里拿不到视频轨：浏览器解析器只给音轨、画面是扩展
      // 截的帧。照常出「截图 + 句子音频」卡，不声称同步——videoClip 成了默认值之后，
      // 这里若还像过去那样直接报错，bilibili 网页制卡会对所有没改过设置的人全挂。
      // 零/负长度窗（字幕时间异常）→ 直接失败，不出无声卡：这条路 requireAudio=true，
      // 而 requireAudio 在 hasRange=false 时不会中止 → 否则静默降级成一张只有图的卡。
      if (payload.clipEndMs! <= payload.clipStartMs!) {
        return remoteMineError(
          'Anki.mineImmersion.bilibili',
          'bilibili 字幕时间窗无效（零/负长度），未制卡',
          detail:
              'clip window <= 0 '
              '(${payload.clipStartMs}..${payload.clipEndMs})',
          // 同一请求重发仍是同一个无效时间窗（与 YouTube 那条同一分型）。
          errorKind: RemoteMineErrorKind.permanent,
        );
      }
      final BilibiliClipRequest bi;
      try {
        // 番剧：音轨是扩展在页面里解析好回传的，这里不发任何网络请求（见 buildPgcRequest）。
        // 稿件：服务端自己用 bvid 查 cid 再取 playurl（未登录也拿得到最高档音轨）。
        bi = usePagePlayurl
            ? _bilibiliClipMiner.buildPgcRequest(
                playurlBody: payload.clipSourcePlayurlBody!,
                startMs: payload.clipStartMs!,
                endMs: payload.clipEndMs!,
                fields: payload.fields,
                sentence: payload.sentence,
                cueSentence: payload.cueSentence,
                documentTitle: payload.documentTitle,
              )
            : await _bilibiliClipMiner.buildRequest(
                bvid: payload.clipSourceId!,
                page: payload.clipSourcePart ?? 1,
                startMs: payload.clipStartMs!,
                endMs: payload.clipEndMs!,
                fields: payload.fields,
                sentence: payload.sentence,
                cueSentence: payload.cueSentence,
                documentTitle: payload.documentTitle,
              );
      } catch (e, st) {
        // 视频不可用 / 无 DASH 音轨 / 网络失败都抛 StateError 或 IO 异常；两个 server 的
        // /api/mine 只 catch FormatException，这里不兜住会 500 整张卡。
        return remoteMineError(
          'Anki.mineImmersion.bilibili',
          // 反馈 Atbl_kOuZK：412 = B 站风控拦了服务端的匿名请求。走到这里说明扩展没在页面
          // 里取到 playurl（旧扩展 / 页面注入失败），单独说清楚，别和「视频不可用」混在一起。
          e is BilibiliApiHttpException && e.statusCode == 412
              ? 'bilibili 拒绝了匿名请求（HTTP 412 风控），未制卡。请把浏览器扩展更新到最新版本后重试'
              : 'bilibili 视频流解析失败，未制卡',
          detail: 'resolve failed: $e',
          error: e,
          stackTrace: st,
          mediaUnavailable: true,
        );
      }
      final ImmersionMiningResult biRes = await ImmersionMiningEngine().mine(
        ImmersionMiningRequest(
          fields: bi.fields,
          // 只解析音轨：封面走 providedCoverBytes（扩展的解码帧）。
          mediaSource: null,
          audioSource: bi.audioSource,
          // B 站 CDN 防盗链：流解析层声明的 Referer 随请求下发给 ffmpeg，不靠按 host 猜
          // （PCDN 域名会轮换，白名单漏一个就 403 → required audio missing）。
          mediaSourceHttpHeaders: bi.httpHeaders,
          clipStartMs: bi.clipStartMs,
          clipEndMs: bi.clipEndMs,
          sentence: bi.sentence,
          cueSentence: bi.cueSentence,
          documentTitle: bi.documentTitle,
          source: AnkiMiningSource.video,
          providedCoverBytes: payload.screenshotBytes,
          // 与 buildImmersionRequest 的非 Netflix 来源同名：媒体库里一眼看得出这张图
          // 是网页解码帧那条路来的。字节由扩展直接给、不经我们编码，恒 JPEG。
          providedCoverName: payload.screenshotBytes == null
              ? null
              : 'web_shot.jpg',
          // 有真实音频源 → 缺音频即失败（与 YouTube、app 内一致），不出无声卡。
          requireAudio: true,
          // 这里**不**下发动图格式与「动图 vs 静态帧」偏好，不是漏了：这条路
          // mediaSource 恒为 null（封面走扩展的解码帧字节），于是引擎里那三个封面来源
          // 闭包全部前置守卫失败——抽动图与抽起点帧都要求有 src，抽当前帧要求
          // stillFallback（服务端路径没有前台播放器）。加上 providedCoverBytes 非空时
          // 引擎在 `if (coverPath == null)` 之前就已把封面写好，那段阶梯整段不被求值。
          // 两个参数无论传什么都到不了任何求值点，传了只会稀释按段切片的源码守卫
          // （守卫用「YouTube 段 → Netflix 锚点」切窗，本段夹在中间，多一份同名字面量
          // 会让「删掉 YouTube 那份真正生效的」照样绿）。
          //
          // stillFormat 相反，**必须**留着：providedCoverBytes 那条短路会按它
          // 归一化编码（immersion_mining_engine.dart 的 cardScreenshotEncodingFor），
          // 用户选的静图格式在这条路上是真生效的。
          stillFormat: _videoMiningStillFormat,
        ),
        compression: compression,
        tempDir: scratchSessionDirectory().path,
        repo: repo,
        onFailure: (String s) => ErrorLogService.instance.logDiagnostic(
          'Anki.mineImmersion.bilibili.extract',
          s,
        ),
      );
      if (biRes.aborted) {
        return remoteMineError(
          'Anki.mineImmersion.bilibili',
          'bilibili 制卡失败：${biRes.abortReason ?? '媒体抽取失败'}',
          detail: biRes.abortReason,
          mediaUnavailable: true,
        );
      }
      return remoteMineResultFromOutcome(biRes.outcome! as MineOutcome);
    }
    // 捕获来源优先级（Netflix GIF）：① 扩展在播放中录到的字幕片段 webm → ffmpeg 转 GIF+音频
    // （唯一不回放的 Netflix GIF 路径，需用户关硬件加速才非黑）；② 后台软解 native 实例（未建
    // 时返 error）；③ 都没有 → 用 2A 截图字节组卡（buildImmersionRequest 内降级）。
    // 录片段还是录动图由**目标模板**决定（[resolveTargetMiningImageMode]）：模板不原样
    // 渲染图片字段时同步片段卡什么都显示不出来。必须在下面的转码之前求值；没录到
    // 片段的来源出不了同步片段，不必问模板。
    final VideoMiningImageMode imageMode = payload.clipBytes == null
        ? _videoMiningImageMode
        : await resolveTargetMiningImageMode(_videoMiningImageMode, repo: repo);
    ImmersionCaptureResult cap = const ImmersionCaptureResult(error: 'skip');
    if (payload.clipBytes != null) {
      // Netflix 批量录制的片段边界即句子边界（seek 到句首 → 录到字幕变化停），整段转码 [0,时长]。
      // 扩展 mineClip 不发段内窗/gifEnd（批量回放全自动、无查词交互、无鼠标/弹窗）→ 无从也无须裁段内窗（V16#4）。
      final int clipDurationMs = payload.clipDurationMs ?? 6000;
      // BUG-1416：动图 vs 静态帧偏好在 Netflix 这条路上过去被结构性吞掉——buildImmersionRequest
      // 恒给 providedCoverBytes，引擎的 imageMode 阶梯（immersion_mining_engine.dart 的
      // `if (coverPath == null)`）根本不会被求值。故必须在**产字节这一层**就按偏好分流。
      final ClipStillTarget? stillTarget = resolveClipStillTarget(
        imageMode: imageMode,
        clipAnchorMs: payload.clipAnchorMs,
        cueStartMs: payload.cueStartMs,
        mineAtMs: payload.mineAtMs,
        durationMs: clipDurationMs,
      );
      if (stillTarget != null) {
        // 偏移误差在真机上可观测，而不是靠猜：锚点不确定度由扩展在 beginClip 前后实测下发。
        ErrorLogService.instance.logDiagnostic(
          'Anki.mineImmersion.netflix.still',
          'imageMode=${imageMode.wireName} '
              'offsetMs=${stillTarget.offsetMs} exact=${stillTarget.exact} '
              'anchorMs=${payload.clipAnchorMs} '
              'anchorUncertaintyMs=${payload.clipAnchorUncertaintyMs} '
              'mineAtMs=${payload.mineAtMs} cueStartMs=${payload.cueStartMs}',
        );
      }
      cap = await transcodeClipToCapture(
        payload.clipBytes!,
        imageMode: imageMode,
        durationMs: clipDurationMs,
        compression: compression,
        tempDir: scratchSessionDirectory().path,
        // 与上面 resolve 的 format 同值：转码按它选编码器 + 输出扩展名 + 降级链，
        // 实际产出格式经 ImmersionCaptureResult.animatedFormat 回传给封面文件名。
        format: animatedFormat,
        // 静帧档的编码格式（默认 JPG）：同样选编码器 + 输出扩展名 + 降级链，
        // 实际产出格式经 ImmersionCaptureResult.stillFormat 回传给封面文件名。
        stillFormat: _videoMiningStillFormat,
        // 音画同步片段格式（片段模式时）：实际产出格式经 ImmersionCaptureResult.clipFormat
        // 回传给封面文件名，扩展名决定卡片上内嵌还是原生播放。
        clipFormat: _videoMiningClipFormat,
        stillTarget: stillTarget,
        // BUG-2192：裁掉录屏片段四周的播放器黑底（扩展按 <video> 几何给的比例矩形）。
        crop: payload.clipCrop,
      );
    } else if (payload.netflixVideoId != null &&
        payload.clipStartMs != null &&
        payload.clipEndMs != null) {
      cap = await ImmersionCaptureChannel.capture(
        netflixVideoId: payload.netflixVideoId!,
        clipStartMs: payload.clipStartMs!,
        clipEndMs: payload.clipEndMs!,
      );
    }
    // 片段模式下**录到了**片段却没导出同步视频，才是真失败（录制有声、导出坏了），
    // 报错而不是悄悄降级成动图。没录到片段的来源（后台软解动图 / 2A 截图）没有视频可
    // 同步，由 buildImmersionRequest 照常用手上的封面出卡——片段模式是默认值，不能让
    // 这些来源整体报错。
    if (imageMode == VideoMiningImageMode.videoClip &&
        payload.clipBytes != null &&
        (!cap.ok || !cap.coverIsVideo || cap.gifBytes == null)) {
      return remoteMineError(
        'Anki.mineImmersion.video',
        '同步视频制卡失败：录制片段未能导出为音画同步视频；请重新录制，或在应用内打开视频后制卡',
        detail: cap.error ?? 'capture did not provide synchronized video',
      );
    }
    // TODO-1303：录制片段（clipBytes）来源本应带音频（Netflix 播放必有音轨）→ audioExpected，
    // 引擎在最终无音频（转码丢音轨）时中止而非静默出无声卡；2A 截图 / 后台软解不可用 → 不强求
    // （截图卡本就无音频不算失败）。
    final bool audioExpected = payload.clipBytes != null;
    final ImmersionMiningResult res = await ImmersionMiningEngine().mine(
      buildImmersionRequest(
        payload,
        cap,
        audioExpected: audioExpected,
        imageMode: imageMode,
      ),
      compression: compression,
      tempDir: scratchSessionDirectory().path,
      repo: repo,
    );
    if (res.aborted) {
      // 来源标签取与封面命名同一个判据（[immersionPayloadFromNetflix]），不再硬编码
      // Netflix：这条兜底路同时服务 primevideo / hulu.jp / tver.jp / bilibili.tv 等
      // （manifest 已纳入、无 clipSource → 立即出卡），它们失败时看到「Netflix 制卡失败」
      // 是错的事实。
      final bool fromNetflix = immersionPayloadFromNetflix(payload);
      return remoteMineError(
        fromNetflix ? 'Anki.mineImmersion.netflix' : 'Anki.mineImmersion.web',
        '${fromNetflix ? 'Netflix' : '网页视频'} 制卡失败：'
        '${res.abortReason ?? '媒体抽取失败'}',
        detail: res.abortReason,
      );
    }
    return remoteMineResultFromOutcome(res.outcome! as MineOutcome);
  }

  @override
  void recordHistory(DictionarySearchResult result) {
    _appModel.mediaHistoryRepo.addToSearchHistory(
      historyKey: DictionaryMediaType.instance.uniqueKey,
      searchTerm: result.searchTerm,
    );
    _appModel.dictRepo.addHistoryResult(
      result,
      _appModel.maximumDictionaryHistoryItems,
    );
  }

  @override
  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) => _searchDictionary(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
  );

  @override
  Future<DictionarySearchResult?> searchDictionaryInLanguage({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required String? language,
    bool? chineseScriptVariants,
  }) => _searchDictionary(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
    language: language,
    chineseScriptVariants: chineseScriptVariants,
  );

  @override
  Future<DictionarySearchResult?> searchDictionaryWithRuby({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required List<FushiRubySpan> rubySpans,
    String? language,
    bool? chineseScriptVariants,
  }) => _searchDictionary(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
    language: language,
    chineseScriptVariants: chineseScriptVariants,
    rubySpans: rubySpans,
  );

  @override
  Future<DictionarySearchResult?> searchDictionaryFiltered({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required RemoteLookupDictionaryConfig dictionaryConfig,
    String? language,
    bool? chineseScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
  }) => _searchDictionary(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
    language: language,
    chineseScriptVariants: chineseScriptVariants,
    rubySpans: rubySpans,
    dictionaryConfig: dictionaryConfig,
  );

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopupFiltered({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required RemoteLookupDictionaryConfig dictionaryConfig,
    String? language,
    bool? chineseScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    RemoteDictionaryPopupTiming? timing,
  }) => _searchDictionaryPopup(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
    timing: timing,
    language: language,
    chineseScriptVariants: chineseScriptVariants,
    rubySpans: rubySpans,
    dictionaryConfig: dictionaryConfig,
  );

  /// 请求方的词典选择 [config] 套在本机（或请求方所选配置视图）的过滤上；null = 请求
  /// 没带选择，按原过滤。
  DictionaryLookupFilters? _requesterFilters(
    RemoteLookupDictionaryConfig? config,
  ) => config == null
      ? null
      : (_view?.lookupFilters ?? _appModel.dictRepo.lookupFilters)
            .forRequesterConfig(config);

  /// [language]：请求方声明的查词语言；null = 旧请求，按本机当前查词语言。
  /// [chineseScriptVariants]：请求方用户的简繁互查开关；null = 用本机开关。
  /// [rubySpans]：请求方原文自带的振假名（以 [term] 为坐标系）；对齐与 ruby 缓存键由
  /// [AppModel._searchDictionaryInLanguage] 负责。
  /// [dictionaryConfig]：请求方配置的词典选择（`dictionaries` 字段）；给了就按它排除与
  /// 排序（[DictionaryLookupFilters.forRequesterConfig]），不叠本机开关。
  Future<DictionarySearchResult?> _searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    String? language,
    bool? chineseScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    RemoteLookupDictionaryConfig? dictionaryConfig,
  }) async {
    // 浏览器 Shift 与 Side Panel 都会在同一词上反复落点。禁用结果缓存会在 FFI
    // 原始结果已命中时仍重复构造 DictionaryEntry 和 popupJson（冷后每次仍需数十
    // 毫秒）；词典/排序/隐藏项设置的所有写路径都会统一清该缓存，因此这里安全复用。
    // 一律走 [_searchDictionaryInLanguage]，不走公开的 [AppModel.searchDictionary]：后者
    // 是本机查词入口，会叠上本机打开作品的作品级配置（[WorkProfileScope.lookupView]，
    // 反馈 kEFPY4cuKZ）。替对端查词只按请求方所选配置的视图（反馈 biLEesNqWb）查，
    // 没选配置（[_view] 为 null）就按 App 的 live 设置——带不带 language 都是同一套词典。
    final DictionarySearchResult source = await _appModel
        ._searchDictionaryInLanguage(
          searchTerm: term,
          searchWithWildcards: wildcards,
          overrideMaximumTerms: maximumTerms,
          useCache: true,
          allowRemoteLookup: false,
          lookupLanguage: language,
          requestedScriptVariants: chineseScriptVariants,
          rubySpans: rubySpans,
          profileView: _view,
          filtersOverride: _requesterFilters(dictionaryConfig),
        );
    if (source.entries.isEmpty) return null;
    // scrollPosition 是 DictionarySearchResult 唯一的可变字段。远端传输复用缓存内容，
    // 但不能把本地历史/页面滚动位置的对象别名暴露给远端 record/full-result 调用方。
    final DictionarySearchResult result = DictionarySearchResult(
      searchTerm: source.searchTerm,
      entries: source.entries,
      bestLength: source.bestLength,
      scrollPosition: 0,
      kanjiResults: source.kanjiResults,
      truncated: source.truncated,
      headwordCount: source.headwordCount,
    );
    result.popupJson = source.popupJson;
    return result;
  }

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopup({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) => _searchDictionaryPopup(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
  );

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopupWithTiming({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required RemoteDictionaryPopupTiming timing,
  }) => _searchDictionaryPopup(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
    timing: timing,
  );

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopupInLanguage({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required String? language,
    bool? chineseScriptVariants,
    RemoteDictionaryPopupTiming? timing,
  }) => _searchDictionaryPopup(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
    timing: timing,
    language: language,
    chineseScriptVariants: chineseScriptVariants,
  );

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopupWithRuby({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required List<FushiRubySpan> rubySpans,
    String? language,
    bool? chineseScriptVariants,
    RemoteDictionaryPopupTiming? timing,
  }) => _searchDictionaryPopup(
    term: term,
    wildcards: wildcards,
    maximumTerms: maximumTerms,
    timing: timing,
    language: language,
    chineseScriptVariants: chineseScriptVariants,
    rubySpans: rubySpans,
  );

  /// [language] / [chineseScriptVariants] / [rubySpans] / [dictionaryConfig] 同
  /// [_searchDictionary]。
  Future<RemoteDictionaryPopupLookup?> _searchDictionaryPopup({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    RemoteDictionaryPopupTiming? timing,
    String? language,
    bool? chineseScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    RemoteLookupDictionaryConfig? dictionaryConfig,
  }) async {
    timing?.reset();
    final Stopwatch? serviceWatch = timing == null
        ? null
        : (Stopwatch()..start());
    Stopwatch? startPhase() => timing == null ? null : (Stopwatch()..start());
    int finishPhase(Stopwatch? watch) {
      watch?.stop();
      return watch?.elapsedMicroseconds ?? 0;
    }

    try {
      // 与 AppModel.searchDictionary 完全相同的规范化与缓存键；wildcards 当前在本地 FFI
      // 路径没有不同语义，未来若实现本地通配符，须将它纳入两种缓存键。
      final Stopwatch? normalizeWatch = startPhase();
      final String searchTerm = normalizeSearchTerm(
        term,
        emojiRegex: AppModel._emojiRegex,
        punctuationRegex: AppModel._punctuationRegex,
        loneSurrogateRegex: AppModel._loneSurrogateRegex,
      );
      // 原文振假名与 AppModel._searchDictionaryInLanguage 同一套对齐（剥句首标点平移、
      // 清洗后基字对不上的段丢弃）。
      final List<FushiRubySpan> alignedRuby = alignRubySpansToSearchTerm(
        raw: term,
        normalized: searchTerm,
        spans: rubySpans,
        punctuationRegex: AppModel._punctuationRegex,
      );
      if (timing != null) {
        timing.normalizeMicros = finishPhase(normalizeWatch);
      }
      if (searchTerm.trim().isEmpty) return null;

      final ProfileSettingsView? view = _view;
      final DictionaryLookupFilters? requesterFilters = _requesterFilters(
        dictionaryConfig,
      );
      final bool simpToTrad = _appModel.lookupChineseSimpToTradFor(
        language,
        prefs: view?.prefs,
        filters: requesterFilters ?? view?.lookupFilters,
        requestedScriptVariants: chineseScriptVariants,
      );
      // 与 _searchLocalDictionary 同键：带 ruby 的查询单独成键（无 ruby 后缀为空）；
      // 按配置视图查时带它的命名空间（App 自己的键不变），按请求方词典选择查时再加
      // 它的指纹命名空间。扫描窗口只取一次，键与交给引擎的是同一个值。
      final int scanLength = FushiDicts.scanLength;
      final String searchCacheKey =
          (view?.lookupCacheNamespace ?? '') +
          AppModel._requesterFiltersNamespace(requesterFilters) +
          buildSearchCacheKey(
            term: searchTerm,
            maxTerms: maximumTerms,
            maxResults: maximumTerms,
            scanLength: scanLength,
            chineseSimpToTrad: simpToTrad,
          ) +
          rubySpansCacheSuffix(alignedRuby);
      final Stopwatch? popupCacheWatch = startPhase();
      final DictionaryPopupCacheEntry? cachedPopup = _appModel.dictRepo
          .getCachedPopupSearch(searchCacheKey);
      if (timing != null) {
        timing.popupCacheMicros = finishPhase(popupCacheWatch);
      }
      if (cachedPopup != null) {
        if (timing != null) timing.cache = 'popup';
        return RemoteDictionaryPopupLookup(
          popupJson: cachedPopup.popupJson,
          bestLength: cachedPopup.bestLength,
        );
      }

      // App 内刚查过同一个词时直接复用完整结果；这里不复制 entries，也不触碰唯一可变的
      // scrollPosition。把紧凑快照写入专用 LRU，后续扩展请求不再依赖完整结果常驻。
      final Stopwatch? fullCacheWatch = startPhase();
      final DictionarySearchResult? cachedFull = _appModel.dictRepo
          .getCachedSearch(searchCacheKey);
      if (timing != null) {
        timing.fullCacheMicros = finishPhase(fullCacheWatch);
      }
      if (cachedFull != null &&
          cachedFull.entries.isNotEmpty &&
          cachedFull.popupJson != null) {
        if (timing != null) timing.cache = 'full';
        final DictionaryPopupCacheEntry entry = (
          popupJson: cachedFull.popupJson!,
          bestLength: cachedFull.bestLength,
        );
        _appModel.dictRepo.cachePopupSearch(searchCacheKey, entry);
        return RemoteDictionaryPopupLookup(
          popupJson: entry.popupJson,
          bestLength: entry.bestLength,
        );
      }

      if (!FushiDicts.isInitialized) return null;
      // 后台查词 isolate 只做 popupOnly：原始结果（后台缓存键带上限 maximumTerms，
      // BUG-1307）→ buildPopupJsonFromLookup，不物化 DictionaryEntry（BUG-1525）。
      final DictionaryLookupFilters filters =
          requesterFilters ??
          view?.lookupFilters ??
          _appModel.dictRepo.lookupFilters;
      final int cacheEpoch = _appModel.dictRepo.resultsCacheEpoch;
      final FushiLookupOutcome? outcome = await FushiDicts.instance
          .lookupInBackground(
            FushiLookupRequest(
              text: searchTerm,
              maxResults: maximumTerms,
              scanLength: scanLength,
              popupOnly: true,
              hiddenDictionaries: filters.hiddenDictionaryNames,
              dictionaryOrder: filters.termDictionaryOrder,
              ffiCacheMaxBytes: _appModel.dictRepo.ffiLookupCacheBudgetBytes,
              chineseSimpToTrad: simpToTrad,
              rubySpans: alignedRuby,
            ),
          );
      if (timing != null && outcome != null) {
        if (outcome.ffiCacheHit) timing.cache = 'ffi';
        timing.ffiCacheMicros = outcome.ffiCacheMicros;
        timing.ffiLookupMicros = outcome.ffiLookupMicros;
        timing.popupJsonMicros = outcome.buildMicros;
      }
      final String? popupJson = outcome?.popupJson;
      if (popupJson == null) return null;
      final int bestLength = outcome!.bestLength;
      final DictionaryPopupCacheEntry entry = (
        popupJson: popupJson,
        bestLength: bestLength,
      );
      if (_appModel.dictRepo.resultsCacheEpoch == cacheEpoch) {
        _appModel.dictRepo.cachePopupSearch(searchCacheKey, entry);
      }
      return RemoteDictionaryPopupLookup(
        popupJson: entry.popupJson,
        bestLength: entry.bestLength,
      );
    } finally {
      if (timing != null) {
        timing.serviceTotalMicros = finishPhase(serviceWatch);
      }
    }
  }

  @override
  Future<RemoteAudioLookup?> lookupAudio({
    required String expression,
    required String reading,
  }) async {
    // TODO-1335 ②：与 app 内查词弹窗同一条 resolveLookupAudioUrl 全源解析（本地库 +
    // fushiRemote + 远程 URL 模板），而非只查本地库——否则仅配了远程发音源（jpod/forvo）
    // 的用户在扩展/远端查词弹窗里恒无单词音频。解析结果可能是本地文件路径或远程 http(s)
    // URL，remoteAudioLookupFromResolvedUrl 统一归一成字节（远程下载、本地读文件），仍经
    // 本地短命 token 播放。
    final String? resolved = await resolveLookupAudioUrl(
      _appModel,
      expression,
      reading,
      profileView: _view,
    );
    return remoteAudioLookupFromResolvedUrl(
      resolved,
      downloadRemote: _downloadRemoteAudioBytes,
      loadLocalFile: (String filePath) async {
        final File audioFile = File(filePath);
        if (!audioFile.existsSync()) return null;
        return audioFile.readAsBytes();
      },
    );
  }

  /// 「选择音频源」菜单（浏览器扩展 / 远端弹窗经 `/api/lookup/audio/list`）：与
  /// app 内弹窗同一份 [listLookupAudioCandidates]，每项再按 [lookupAudio] 的同一
  /// 归一化取回字节（本机短命 token 播放）。并发下载、上限 12 项——远端列表型源
  /// 一个词可能给出几十条录音，菜单只需要够挑。取不回字节的候选直接略过。
  @override
  Future<List<RemoteAudioChoice>> listAudio({
    required String expression,
    required String reading,
  }) async {
    final List<WordAudioCandidate> candidates =
        (await listLookupAudioCandidates(
          _appModel,
          expression,
          reading,
          profileView: _view,
        )).take(12).toList(growable: false);
    final List<RemoteAudioLookup?> audios =
        await Future.wait(<Future<RemoteAudioLookup?>>[
          for (final WordAudioCandidate c in candidates)
            remoteAudioLookupFromResolvedUrl(
              c.ref,
              downloadRemote: _downloadRemoteAudioBytes,
              loadLocalFile: (String filePath) async {
                final File audioFile = File(filePath);
                if (!audioFile.existsSync()) return null;
                return audioFile.readAsBytes();
              },
            ),
        ]);
    return <RemoteAudioChoice>[
      for (int i = 0; i < candidates.length; i++)
        if (audios[i] != null)
          RemoteAudioChoice(
            name: lookupAudioSourceDisplayName(candidates[i].source),
            variant: candidates[i].variant,
            audio: audios[i]!,
          ),
    ];
  }

  /// TODO-1335 ②：服务端下载远程发音源字节（Forvo/jpod/fushiRemote 解析出的 http(s)
  /// URL）。复用 AppModel 的 keep-alive http client；失败写错误日志并回 null（弹窗降级为
  /// 无音频，绝不抛断查词）。
  Future<RemoteAudioLookup?> _downloadRemoteAudioBytes(Uri uri) async {
    try {
      final http.Response resp = await _appModel._remoteLookupClient
          .get(uri)
          .timeout(kRemoteAudioReceiveTimeout);
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
      return RemoteAudioLookup(
        bytes: resp.bodyBytes,
        contentType: remoteAudioContentTypeFromResponse(
          uri,
          resp.headers['content-type'],
        ),
      );
    } catch (e, st) {
      ErrorLogService.instance.log('lookupAudio.downloadRemote', e, st);
      return null;
    }
  }
}

/// [AppModel.browserExtensionThemeColors] 的全部设置输入：App 当前生效的一份，或浏览器
/// 扩展所选配置的只读视图（反馈 biLEesNqWb）。两条路走同一个变量表构造，不各写一份。
typedef _PopupAppearanceInputs = ({
  ThemeNotifier theme,
  int dictionaryColumns,
  double dictionaryFontSize,
  LookupSize popupSize,
  bool swipeToClose,
  double wheelSpeed,
  bool instantScroll,
  double instantScrollWheelStep,
  PopupDisplayPrefs displayPrefs,
  bool einkMode,
});

/// [AppModel] 给自动备份的宿主实现（备份服务、导出锁、复习库快照、失败提示）。
class _AppAutoBackupHost implements AutoBackupHost {
  _AppAutoBackupHost(this._app);

  final AppModel _app;

  @override
  String get databaseDirectory => _app.databaseDirectory.path;

  @override
  AutoBackupSettings readSettings() => _app.autoBackupSettings;

  @override
  bool get supportsCustomFolder =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  BackupService createBackupService() => _app.createBackupService();

  @override
  Map<BackupCategory, String> get contentTreeRoots => <BackupCategory, String>{
    BackupCategory.books: EngineStorageArea.epubBooks.pathUnder(
      _app.appDirectory.path,
    ),
    BackupCategory.audiobooks: EngineStorageArea.audiobooks.pathUnder(
      _app.appDirectory.path,
    ),
    BackupCategory.fonts: AppStorageArea.customFonts.pathUnder(
      _app.appDirectory.path,
    ),
    BackupCategory.games: AppStorageArea.gameCovers.pathUnder(
      _app.appDirectory.path,
    ),
    BackupCategory.dictionary: _app.dictionaryResourceDirectory.path,
  };

  @override
  String get srsMediaRoot =>
      SrsMediaStore.mediaRootFor(_app.databaseDirectory).path;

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
    final SrsGenState state = SrsGen4Migration.status(
      _app.databaseDirectory.path,
    ).state;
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
    msg: t.restore_points_pre_operation_failed(reason: reason),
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
        _app.autoBackupSettings.copyWith(mirrorFolder: () => folder),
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
          final String? url = await repo.getFushiClientUrl();
          if (url == null || url.isEmpty) return null;
          return await repo.getFushiClientFingerprint(url) ?? url;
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
    final SyncBackend backend = channel.backend;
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

  /// 配对记下的服务器名：[hostIdentity] 那台 host（hostId / 地址对得上）的设备名，否则第一条启用的、有设备名的
  /// 地址；都没有用通用名。
  static Future<String> _serverName(
    SyncRepository repo, {
    String? hostIdentity,
  }) async {
    final List<FushiClientUrl> urls = await repo.getFushiClientUrls();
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
                urls.where(
                  (FushiClientUrl u) =>
                      u.hostId == hostIdentity || u.url == hostIdentity,
                ),
              )) ??
        named(urls.where((FushiClientUrl u) => u.enabled)) ??
        t.sync_backend_fushi_server;
  }

  /// 与 [serverTarget] 认同一台 host：互联会话已经选定 host 时按它的身份取名（[serverTarget] 的标签也这么取），
  /// 还没选定（不为了显示名字去选路 / 联网）才退到第一条有名字的启用地址。
  @override
  Future<String?> serverLabel() async {
    final SyncRepository repo = SyncRepository(_app.database);
    final SyncChannel? channel = await _serverBackupChannel(repo);
    if (channel == null) return null;
    final SyncBackend backend = channel.backend;
    return _serverName(
      repo,
      hostIdentity: backend is InterconnectSyncBackend
          ? backend.resolvedHostIdentity
          : null,
    );
  }

  /// 没有互联通道返回 null；配对失效 / 连不上抛 [BackupMirrorException]（与云端同一套错误归类）。目标键是
  /// 所连 host 的身份（[InterconnectSyncBackend.connectedHostIdentity]：配对的 hostId，老条目退到地址）的哈希。
  @override
  Future<AutoBackupMirrorTarget?> serverTarget() async {
    final SyncRepository repo = SyncRepository(_app.database);
    final SyncChannel? channel = await _serverBackupChannel(repo);
    if (channel == null) return null;
    final SyncBackend backend = channel.backend;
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
          return backend is InterconnectSyncBackend
              ? await backend.connectedHostIdentity()
              : null;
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

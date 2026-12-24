import 'ratchet.dart';
import 'rules/backup_merge_database_handle.dart';
import 'rules/batch_db_writes.dart';
import 'rules/boundary_failures_are_exceptions.dart';
import 'rules/episode_session_threading.dart';
import 'rules/exit_code_from_table.dart';
import 'rules/host_assembly_shape.dart';
import 'rules/import_section_order.dart';
import 'rules/isolate_with_roots.dart';
import 'rules/loop_db_reads.dart';
import 'rules/manga_chapter_navigation_boundary.dart';
import 'rules/no_dynamic_calls.dart';
import 'rules/no_legacy_design_import.dart';
import 'rules/no_raw_design_controls.dart';
import 'rules/no_state_error_receiver.dart';
import 'rules/ops_gate_reads.dart';
import 'rules/partial_index_lookup.dart';
import 'rules/platform_dirs_via_app_paths.dart';
import 'rules/playback_play_sites.dart';
import 'rules/popup_projection_via_selection.dart';
import 'rules/preferences_via_prefs_core.dart';
import 'rules/process_entry_claims_scratch_session.dart';
import 'rules/pure_dart_package_imports.dart';
import 'rules/raw_pref_access.dart';
import 'rules/reader_position_single_writer.dart';
import 'rules/remote_json_parse.dart';
import 'rules/seek_landing_guess.dart';
import 'rules/source_root_via_registry.dart';
import 'rules/stat_fact_reads_via_service.dart';
import 'rules/storage_write_access.dart';
import 'rules/stored_path_compare_by_value.dart';
import 'rules/stored_path_expect_mismatch.dart';
import 'rules/stored_path_untyped_leak.dart';
import 'rules/sync_stage_error_boundary.dart';
import 'rules/tree_bytes_via_storage_walk.dart';
import 'rules/video_rows_via_intake.dart';

/// 插件注册的全部规则。新增一条代码不变式 = 在这里加一个规则类 + 它的单测。
List<RatchetedRule> fushiRules() => <RatchetedRule>[
  BackupMergeDatabaseHandleRule(),
  BoundaryFailuresAreExceptions(),
  HostAssemblyShape(),
  LoopDbReadsRule(),
  MangaChapterNavigationBoundaryRule(),
  NoLegacyDesignImport(),
  NoRawDesignControls(),
  NoStateErrorReceiver(),
  PartialIndexLookupRule(),
  PlatformDirsViaAppPaths(),
  PopupProjectionViaSelection(),
  PreferencesViaPrefsCoreRule(),
  ProcessEntryClaimsScratchSession(),
  PureDartPackageImports(),
  RemoteJsonParseRule(),
  StatFactReadsViaService(),
  SyncStageErrorBoundaryRule(),
  PlaybackPlaySitesRule(),
  EpisodeSessionThreadingRule(),
  ExitCodeFromTableRule(),
  SeekLandingGuessRule(),
  SeekTargetUnwrapRule(),
  StoredPathCompareByValue(),
  StoredPathExpectMismatch(),
  StoredPathUntypedLeak(),
  StorageWriteAccessRule(),
  OpsGateReadsRule(),
  RawPrefAccessRule(),
  ReaderPositionSingleWriter(),
  TreeBytesViaStorageWalk(),
  VideoRowsViaIntakeRule(),
  BatchDbWritesRule(),
  SourceRootViaRegistryRule(),
  ImportSectionOrderRule(),
  NoDynamicCallsRule(),
  IsolateWithRootsRule(),
];

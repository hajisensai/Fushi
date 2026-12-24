import 'backup_merge_database_handle.dart';
import 'batch_db_writes.dart';
import 'boundary_failures_are_exceptions.dart';
import 'episode_session_threading.dart';
import 'exit_code_from_table.dart';
import 'host_assembly_shape.dart';
import 'import_section_order.dart';
import 'isolate_with_roots.dart';
import 'ledger.dart';
import 'loop_db_reads.dart';
import 'manga_chapter_navigation_boundary.dart';
import 'no_dynamic_calls.dart';
import 'no_legacy_design_import.dart';
import 'ops_gate_reads.dart';
import 'no_raw_design_controls.dart';
import 'no_state_error_receiver.dart';
import 'partial_index_lookup.dart';
import 'platform_dirs_via_app_paths.dart';
import 'playback_play_sites.dart';
import 'popup_projection_via_selection.dart';
import 'preferences_via_prefs_core.dart';
import 'process_entry_claims_scratch_session.dart';
import 'pure_dart_package_imports.dart';
import 'raw_pref_access.dart';
import 'reader_position_single_writer.dart';
import 'remote_json_parse.dart';
import 'seek_landing_guess.dart';
import 'seek_target_unwrap.dart';
import 'source_root_via_registry.dart';
import 'stat_fact_reads_via_service.dart';
import 'storage_write_access.dart';
import 'stored_path_compare_by_value.dart';
import 'stored_path_expect_mismatch.dart';
import 'stored_path_untyped_leak.dart';
import 'sync_stage_error_boundary.dart';
import 'tree_bytes_via_storage_walk.dart';
import 'video_rows_via_intake.dart';

/// 全部规则的账。`lib/src/rules.dart` 的规则类各持其中一份，门校验两边一一对应。
List<RuleLedger> fushiLedgers() => <RuleLedger>[
  BackupMergeDatabaseHandle.ledger,
  BoundaryFailures.ledger,
  HostAssemblyShapes.ledger,
  LoopDbReads.ledger,
  MangaChapterNavigationBoundary.ledger,
  LegacyDesignImports.ledger,
  DesignControls.ledger,
  StateErrorReceivers.ledger,
  PartialIndexLookups.ledger,
  PlatformDirs.ledger,
  PopupProjection.ledger,
  PreferencesViaPrefsCore.ledger,
  ProcessEntries.ledger,
  PureDartPackages.ledger,
  RemoteJsonParse.ledger,
  StatFactReads.ledger,
  SyncStageErrorBoundary.ledger,
  PlaybackPlaySites.ledger,
  EpisodeSessionThreading.ledger,
  ExitCodeFromTable.ledger,
  SeekLandingGuess.ledger,
  SeekTargetUnwrap.ledger,
  StoredPathComparisons.ledger,
  StoredPathExpectMismatches.ledger,
  StoredPathUntypedLeaks.ledger,
  StorageWriteAccessLedger.ledger,
  OpsGateReads.ledger,
  RawPrefAccessLedger.ledger,
  ReaderPositionWriters.ledger,
  TreeBytesWalks.ledger,
  VideoRowsViaIntake.ledger,
  BatchDbWrites.ledger,
  SourceRootViaRegistry.ledger,
  ImportSectionOrder.ledger,
  DynamicCalls.ledger,
  IsolateWithRoots.ledger,
];

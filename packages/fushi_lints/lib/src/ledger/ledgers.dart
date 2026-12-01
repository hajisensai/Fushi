import 'backup_merge_kernel_tables.dart';
import 'host_assembly_shape.dart';
import 'ledger.dart';
import 'no_legacy_design_import.dart';
import 'no_raw_design_controls.dart';
import 'platform_dirs_via_app_paths.dart';
import 'preferences_via_prefs_core.dart';
import 'process_entry_claims_scratch_session.dart';
import 'pure_dart_package_imports.dart';
import 'remote_json_parse.dart';
import 'sync_kernel_write_marked.dart';
import 'sync_stage_error_boundary.dart';
import 'tree_bytes_via_storage_walk.dart';

/// 全部规则的账。`lib/src/rules.dart` 的规则类各持其中一份，门校验两边一一对应。
List<RuleLedger> fushiLedgers() => <RuleLedger>[
  BackupMergeKernelTables.ledger,
  HostAssemblyShapes.ledger,
  LegacyDesignImports.ledger,
  DesignControls.ledger,
  PlatformDirs.ledger,
  PreferencesViaPrefsCore.ledger,
  ProcessEntries.ledger,
  PureDartPackages.ledger,
  RemoteJsonParse.ledger,
  SyncKernelWriteMarks.ledger,
  SyncStageErrorBoundary.ledger,
  TreeBytesWalks.ledger,
];

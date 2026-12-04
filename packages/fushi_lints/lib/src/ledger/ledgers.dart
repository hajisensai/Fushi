import 'episode_session_threading.dart';
import 'host_assembly_shape.dart';
import 'isolate_with_roots.dart';
import 'ledger.dart';
import 'no_legacy_design_import.dart';
import 'no_raw_design_controls.dart';
import 'platform_dirs_via_app_paths.dart';
import 'playback_play_sites.dart';
import 'preferences_via_prefs_core.dart';
import 'process_entry_claims_scratch_session.dart';
import 'pure_dart_package_imports.dart';
import 'seek_landing_guess.dart';
import 'stored_path_compare_by_value.dart';
import 'stored_path_expect_mismatch.dart';
import 'stored_path_untyped_leak.dart';
import 'tree_bytes_via_storage_walk.dart';

/// 全部规则的账。`lib/src/rules.dart` 的规则类各持其中一份，门校验两边一一对应。
List<RuleLedger> fushiLedgers() => <RuleLedger>[
  HostAssemblyShapes.ledger,
  LegacyDesignImports.ledger,
  DesignControls.ledger,
  PlatformDirs.ledger,
  PreferencesViaPrefsCore.ledger,
  ProcessEntries.ledger,
  PureDartPackages.ledger,
  PlaybackPlaySites.ledger,
  EpisodeSessionThreading.ledger,
  SeekLandingGuess.ledger,
  StoredPathComparisons.ledger,
  StoredPathExpectMismatches.ledger,
  StoredPathUntypedLeaks.ledger,
  TreeBytesWalks.ledger,
  IsolateWithRoots.ledger,
];

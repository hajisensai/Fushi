import 'ratchet.dart';
import 'rules/episode_session_threading.dart';
import 'rules/host_assembly_shape.dart';
import 'rules/isolate_with_roots.dart';
import 'rules/no_legacy_design_import.dart';
import 'rules/no_raw_design_controls.dart';
import 'rules/platform_dirs_via_app_paths.dart';
import 'rules/playback_play_sites.dart';
import 'rules/preferences_via_prefs_core.dart';
import 'rules/process_entry_claims_scratch_session.dart';
import 'rules/pure_dart_package_imports.dart';
import 'rules/seek_landing_guess.dart';
import 'rules/stored_path_compare_by_value.dart';
import 'rules/stored_path_expect_mismatch.dart';
import 'rules/stored_path_untyped_leak.dart';
import 'rules/tree_bytes_via_storage_walk.dart';

/// 插件注册的全部规则。新增一条代码不变式 = 在这里加一个规则类 + 它的单测。
List<RatchetedRule> fushiRules() => <RatchetedRule>[
  HostAssemblyShape(),
  NoLegacyDesignImport(),
  NoRawDesignControls(),
  PlatformDirsViaAppPaths(),
  PreferencesViaPrefsCoreRule(),
  ProcessEntryClaimsScratchSession(),
  PureDartPackageImports(),
  PlaybackPlaySitesRule(),
  EpisodeSessionThreadingRule(),
  SeekLandingGuessRule(),
  StoredPathCompareByValue(),
  StoredPathExpectMismatch(),
  StoredPathUntypedLeak(),
  TreeBytesViaStorageWalk(),
  IsolateWithRootsRule(),
];

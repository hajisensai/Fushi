// The register of what this repository's tools leave on a disk and could make
// again: the only things fushi/tool/disk_room.dart ever deletes.
//
// Adding a tool that writes something large: register it here -- in
// [kDiskProducts] when it may be deleted once nobody uses it, in [kDiskKept]
// (with why) when not. disk_products_guard_test.dart fails for a directory in a
// .gitignore of ours, a Cargo workspace or a temporary directory of a tool that
// is in neither.
import 'dart:io' show Platform;

/// Where a product is found.
enum DiskPlace {
  /// Under every checkout of this repository on this machine.
  checkout,

  /// In the system's directory for temporary files.
  temp,
}

/// What makes a directory for temporary files, each with a random part of its
/// own form ([tempEntry]).
enum TempMaker {
  /// Directory.createTemp (the SDK's runtime/bin/directory_*.cc).
  dart,

  /// fs.mkdtemp (libuv).
  node,

  /// `mktemp -d prefixXXXXXX`.
  mktemp,

  /// tempfile.mkdtemp, tempfile.TemporaryDirectory.
  python,

  /// `[Guid]::NewGuid().ToString("N")`: ours have no other.
  powershell,
}

/// Something our tools make again when it is missing.
class DiskProduct {
  const DiskProduct({
    required this.id,
    required this.place,
    this.paths = const <String>[],
    this.temp = const <TempMaker, List<String>>{},
    this.ownRepositories = const <String>[],
    required this.madeBy,
    required this.again,
    required this.idle,
    this.shortIdle = const Duration(hours: 1),
  });

  final String id;
  final DiskPlace place;

  /// [DiskPlace.checkout]: paths below its root, `*` one path segment (or part
  /// of one). The first product a path is of has it.
  final List<String> paths;

  /// [DiskPlace.temp]: prefixes a tool of ours passes to createTemp / mkdtemp
  /// there, as they are, by what makes the directory: an entry is one of them
  /// followed by that one's random part ([tempEntry]) and nothing else.
  final Map<TempMaker, List<String>> temp;

  /// Repositories its maker puts right in it, by name, with nothing in them
  /// that is not elsewhere. Any other one keeps what holds it.
  final List<String> ownRepositories;

  /// Who writes it.
  final String madeBy;

  /// What makes it again.
  final String again;

  /// Nothing in it written for this long: deleted, however much is free.
  final Duration idle;

  /// The same when the disk is short; on a machine that is somebody's own at
  /// least [kOwnMachineShortIdle].
  final Duration shortIdle;
}

/// The least a product was unused when a disk that ran short takes it, where
/// the machine is not one made for a session and thrown away after it.
const Duration kOwnMachineShortIdle = Duration(days: 1);

/// What a cleanup calls a directory it is deleting, beside where it was: a name
/// in the same directory needs no room on a full disk, a new directory does.
/// Its end says what it is: nobody calls what is to stay so.
String asideName(int pid, int n) => 'fushi-disk-room-$pid-$n.deleting';
final RegExp kAside = RegExp(r'^fushi-disk-room-\d+-\d+\.deleting$');

/// Every such name, for git and for [DiskProduct.paths].
const String kAsidePattern = 'fushi-disk-room-*.deleting';

/// The first product: what is left of others where a cleanup was killed. It is
/// looked for beside each of them ([DiskPlace.temp]: there, by [kAside]).
final DiskProduct kMovedAside = DiskProduct(
  id: 'moved-aside',
  place: DiskPlace.checkout,
  paths: <String>{
    for (final DiskProduct p in _made)
      for (final String path in p.paths)
        '${path.substring(0, path.lastIndexOf('/') + 1)}$kAsidePattern',
  }.toList(),
  madeBy: 'disk_room.dart, ended while it deleted',
  again: 'never needed',
  idle: Duration.zero,
  shortIdle: Duration.zero,
);

final List<DiskProduct> kDiskProducts = <DiskProduct>[kMovedAside, ..._made];

const List<DiskProduct> _made = <DiskProduct>[
  DiskProduct(
    id: 'cargo-target',
    place: DiskPlace.checkout,
    paths: <String>['native/*/target', 'native/*/tools/*/target'],
    madeBy: 'cargo (tool/native_libs.*, tool/rust_test.sh, cargo test)',
    again:
        'the next cargo run; the libraries themselves are kept in '
        'native/*/prebuilt and ~/.cache/fushi-native-cache',
    idle: Duration(days: 3),
  ),
  DiskProduct(
    id: 'test-build',
    place: DiskPlace.checkout,
    paths: <String>[
      'fushi/build/test_cache',
      'fushi/build/unit_test_assets',
      'fushi/build/native_assets',
      'fushi/build/*.cache.dill.track.dill',
      'packages/*/build',
      'packages/*/.dart_tool/test',
      'packages/*/.dart_tool/flutter_build',
      '.dart_tool/dartdev',
    ],
    madeBy: 'flutter test, dart test, dart run',
    again: 'the next test (about a minute more)',
    idle: Duration(days: 3),
  ),
  DiskProduct(
    id: 'app-build',
    place: DiskPlace.checkout,
    paths: <String>[
      'fushi/build/*',
      'build',
      'fushi/.dart_tool/flutter_build/*',
      'fushi/android/.gradle',
      'fushi/android/.cxx',
      'fushi/android/*/.cxx',
      'fushi/integration_test/support/*/build',
      'fushi/android/gradle/engine-routing-test/.gradle',
      'fushi/android/gradle/engine-routing-test/build',
      'packages/*/android/build',
      'third_party/*/android/build',
    ],
    madeBy: 'flutter build / run, Gradle, CMake',
    again: 'the next build of the app',
    // An app or APK in it may be what somebody runs.
    idle: Duration(days: 14),
  ),
  DiskProduct(
    id: 'cmake-build',
    place: DiskPlace.checkout,
    paths: <String>[
      'native/*/build',
      'native/*/build-*',
      'native/*/tests/build',
      'native/*/tests/*/build',
    ],
    madeBy: 'native/*/build_*.{sh,ps1}',
    again: 'tool/native_libs.*',
    idle: Duration(days: 7),
  ),
  DiskProduct(
    id: 'tool-temp',
    place: DiskPlace.temp,
    // Each is what one tool passes to createTemp / mkdtemp, removes itself, and
    // leaves when it is killed: disk_products_guard_test.dart finds them. No
    // pattern: `fushi-` and `fushi_` also begin what people and the app put
    // there. Nothing here that a process keeps without having it open, or that
    // is kept on purpose ([kDiskKeptTemp]).
    temp: <TempMaker, List<String>>{
      TempMaker.dart: <String>[
        // flutter test / run / build: about 1 GB each.
        'flutter_tools.',
        'dart_native_assets_',
        // package:test.
        'dart_test.',
        'dart_test.exec.',
        'dart_test.kernel.',
        'dart_test.vm.',
        // tool/ and fushi/tool/.
        'fushi-chrome-probe-',
        'fushi-analyze-',
        'fushi-ask-',
        'fushi-dump-',
        'fushi-link-',
        'fushi_db_fixture_',
        'bug_index_merge_',
        'git_objects_',
        'heavy_guest_',
        'rwkv_fixture_',
        'sched_itest_',
        'sched_job_',
        'sched_pubkey',
        'suite_crates_',
        'suite_reads_',
        'ui_perf_index',
        'ui_perf_key',
      ],
      // The Chrome profiles are the large ones.
      TempMaker.node: <String>[
        'rph-chrome-',
        'fushi-yt-rec-',
        'official-manifest-',
        'signed-shards-',
      ],
      TempMaker.mktemp: <String>[
        'fushi-mihon-build.',
        'fushi-mihon-smoke.',
        'fushi-libplacebo.',
      ],
      TempMaker.python: <String>[
        'fushi-vendored-publish-',
        'fushi-vendored-verify-',
        'fushi_db_bench_',
        'fushi_greedy_',
        'fushi_promote_',
        'git_objects_',
      ],
      TempMaker.powershell: <String>[
        'fushi-mihon-build-',
        'fushi-mihon-smoke-',
      ],
    },
    madeBy: 'flutter, dart test and tools that were killed',
    again: 'never needed: each run makes its own',
    idle: Duration(days: 3),
    shortIdle: Duration(hours: 2),
  ),
  DiskProduct(
    id: 'submit-mailbox',
    place: DiskPlace.temp,
    temp: <TempMaker, List<String>>{
      TempMaker.dart: <String>['fushi-submit-'],
    },
    ownRepositories: <String>['box.git'],
    madeBy:
        'fushi/tool/sched/sched_session_queue.dart, killed while its job was '
        'away: it deletes the directory when the job ends',
    again:
        'never needed: box.git is what this run had read of the mailbox, which '
        'is a repository elsewhere',
    idle: Duration(days: 3),
    // It may wait for an answer for hours, with nothing open or written.
    shortIdle: Duration(days: 1),
  ),
];

/// A directory our tools make that is not deleted, and why. Same spelling as
/// [DiskProduct.paths] of a checkout.
const Map<String, String> kDiskKept = <String, String>{
  '.dart_tool':
      'package_config.json, the SDK record and the links to the patched '
      'packages: without them the checkout does not build until a pub get; '
      'what is large in it is registered above',
  'fushi/.dart_tool': 'as .dart_tool',
  'packages/*/.dart_tool': 'as .dart_tool',
  'fushi/.fvm': 'which SDK FVM uses',
  '.codex-test': 'evidence of test runs, and the locks of heavy runs',
  'fushi/.codex-test': 'as .codex-test',
  'fushi/integration_test/.dist':
      'a few KB, written by the worker running an '
      'integration test',
  'test_screenshots': 'evidence',
  'fushi/test_screenshots': 'evidence',
  '.claude/worktrees': 'checkouts',
  '.worktrees': 'checkouts',
  '.signing': 'keys',
  'dist': 'packages somebody made to use',
  'docs/superpowers': 'notes',
  'native/*/prebuilt':
      'the libraries the app and its tests load; a few MB each, copied from '
      '~/.cache/fushi-native-cache, which keeps the last few by itself '
      '(tool/native_libs.*)',
  'native/*/model': 'downloaded by hand',
  'native/*/tools/oracle/upstream': 'cloned by hand',
  'native/*/.anki-src': 'cloned by hand',
  'native/*/vcpkg_installed':
      'hours to build again, on the machines that build it at all',
  'third_party/media_kit_libs_ios_video/ios/.cache':
      'unpacked by pod install only: a build without one would miss it',
  'third_party/media_kit_libs_ios_video/ios/Frameworks': 'the same',
  'third_party/media_kit_libs_macos_video/macos/.cache': 'the same',
  'third_party/media_kit_libs_macos_video/macos/Frameworks': 'the same',
  'third_party/media_kit_video/common/darwin/.cache': 'the same',
  'third_party/media_kit_video/ios/Headers': 'the same',
  'third_party/media_kit_video/macos/Headers': 'the same',
  'fushi/android/captures': 'evidence',
  'native/*/dist': 'packages somebody made to use',
  'native/*/.galhook-evidence': 'evidence',
  'packages/fushi_server/docker/config': "a server's data",
  'packages/fushi_server/docker/media': "a server's data",
  'tool/remote_adapt/dist': 'packages somebody made to use',
  'tools/decky-fushi-lens/dist': 'packages somebody made to use',
  '.vibe-coxswain': "another tool's",
  '.ccg': "another tool's",
  '.superpowers': "another tool's",
  '.codex-remote-attachments': 'what somebody attached',
};

/// The same for directories that stay wherever they are, by name.
const Map<String, String> kDiskKeptNames = <String, String>{
  '.idea': 'an editor',
  '.atom': 'an editor',
  '.svn': 'none of ours',
  '.vagrant': 'none of ours',
  '.buildlog': 'none of ours',
  '.pub': 'none of ours',
  '.pub-cache': 'none of ours',
  'api': 'none of ours',
  'xcuserdata': 'an editor',
  'node_modules': 'npm install, over the network',
  'pylib': 'pip install, over the network',
  'Pods': 'pod install, over the network',
  '.symlinks': 'pod install',
  'DerivedData': "Xcode's own, elsewhere",
  '__pycache__': 'a few KB',
  'ephemeral': 'a few MB, and the project does not open without it',
  'flutter_assets': 'a few KB',
  '.generated': 'a few KB',
  '*sync': 'none of ours',
  '.kotlin': 'a few KB',
  'dd': 'built by hand on a Mac for a test helper',
  '*.xcodeproj': 'a few KB',
  'AlertTapper.xcodeproj': 'a few KB',
  'TouchTapper.xcodeproj': 'a few KB',
  'x64': "Visual Studio's, none are made",
  'x86': "Visual Studio's, none are made",
  'bin': 'a few MB, built by hand',
  'obj': 'a few MB, built by hand',
  'out': 'a few MB, built by hand',
  '.cache': 'a few MB',
  '.dev': 'a few KB',
  '.fushi-dev': 'a few KB',
  'popup': 'a few KB',
  '.wrangler': 'a local database somebody works with',
};

/// What is in the directory for temporary files and stays, whatever is deleted
/// there, and why. A `*` at the end: every name that begins so.
const Map<String, String> kDiskKeptTemp = <String, String>{
  'fushi_scratch':
      "the app's own (packages/fushi_core scratch_root.dart): it has session "
      'locks and a sweep of its own',
  'fushi_gal_voice':
      'voices the galgame hook writes and the app looks up by path '
      '(galgame_audio_source.dart); closed as soon as they are written',
  'fushi-local-gate': 'logs of local gates (fushi/tool/local_gate.dart)',
  'fushi-wt': 'where somebody may keep checkouts',
  'fushi-cloud-*':
      "a cloud worker's, for as long as it lives, with nothing open in it "
      '(fushi/tool/cloud_worker.dart)',
  'fushi-dist-*':
      "a worker's, reused by its next batch and bounded by "
      'dist_test/worker_cache.sh',
  'fushi-update-video-*':
      'kept on purpose with --keep-work (update_video/compose.py)',
  'fushi_p2p_host_*':
      'the data of a host somebody runs by hand (p2p_host_harness.dart)',
};

/// What our tools keep in the heavy state directory for every checkout to use
/// and bound themselves, and how: a cleanup leaves it, and nothing else has to.
const Map<String, String> kDiskKeptState = <String, String>{
  'suite-results':
      'green test suites (fushi/tool/test_flow/suite_results.dart): at most '
      '256 MB / 40000 files, the least recently used go first, none older than '
      '7 days; deleted, those suites run again',
  'suite-edges-v3.json':
      'the imports of every Dart file seen (suite_inputs.dart): one file of a '
      'few MB, written anew without what is not in the tree when it doubles',
  'suite-crates-v1.json':
      'what the native crates of the last trees are built from '
      '(suite_inputs.dart): one file of a few KB, 30 trees at most',
};

/// Whether [kDiskKeptTemp] names the entry [name].
bool keptTemp(String name) => kDiskKeptTemp.keys.any(
  (String k) => k.endsWith('*')
      ? name.startsWith(k.substring(0, k.length - 1))
      : name == k,
);

/// The name of a directory that one of the makers in [temp] made with one of
/// its prefixes on [os] ([Platform.operatingSystem]), in exactly the form it
/// has there.
///
/// Where that form takes in what a person would write -- a number, a date, a
/// word, a word with a number before or after it -- such a name is a person's:
/// a few of the random ones look so too, and stay. Not on Linux where Dart made
/// it: six capitals are all such a name has, so nothing tells `BACKUP` from a
/// random one, and only the directory's permissions and age do.
RegExp tempEntry(Map<TempMaker, List<String>> temp, {String? os}) => RegExp(
  '^(?:${<String>[for (final MapEntry<TempMaker, List<String>> e in temp.entries) '(?:${e.value.map(RegExp.escape).join('|')})${_random(e.key, os ?? Platform.operatingSystem)}'].join('|')})\$',
);

String _random(TempMaker maker, String os) {
  const String person =
      r'(?!(?:[\d_-]*[A-Za-z]?[a-z_]*|[\d_-]*[A-Z]+|[A-Za-z]?[a-z_]*[\d_]*|[A-Z]+\d*|'
      r'(?:[A-Z]?[a-z]{2,}|[A-Z]\d+)+)$)';
  // mkdtemp of every libc, and libuv's own on Windows.
  const String six = '$person[A-Za-z0-9]{6}';
  return switch (maker) {
    TempMaker.dart => switch (os) {
      'macos' => six,
      // `%x` of 32 bits; a GUID when there is one so called.
      'windows' =>
        r'(?:(?!\d+$)[0-9a-f]{7,8}|'
            r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})',
      _ => '[A-Z]{6}',
    },
    TempMaker.node || TempMaker.mktemp => six,
    TempMaker.python => '$person[a-z0-9_]{8}',
    TempMaker.powershell => '[0-9a-f]{32}',
  };
}

/// A `*` pattern of [DiskProduct.paths] as a regular expression for the whole
/// path below a checkout.
RegExp diskPattern(String path) => RegExp(
  '^${path.split('*').map(RegExp.escape).join(r'[^/]*')}\$',
  caseSensitive: !Platform.isWindows,
);

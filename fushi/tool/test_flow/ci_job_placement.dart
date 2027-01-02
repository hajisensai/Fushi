/// Where every job of every GitHub Actions workflow may run: on a machine of
/// ours that the scheduler hands it to, or only on a hosted one, and then why.
/// Written once, here; docs/agent/ci.md "哪些 job 由自己的机器代跑" has the
/// protocol and the stages. test/build/ci_job_placement_guard_test.dart
/// compares it with the workflows: a new job without a line here is red, and
/// so is one that holds a credential and is not hosted.
///
/// A job of ours says what it says as a commit status that only the trusted
/// scheduler on the maintainer's own machine writes, after it read the logs;
/// the hosted job of the same name finds it and is done. Without it (that
/// machine is off) the hosted one runs as ever. So a line here never takes a
/// check away.
library;

import 'shared_jobs.dart' show kAffectedJob, kExtensionJob, kPackageJob;

/// A kind of machine the scheduler has. A cloud machine is a [linux] one; the
/// other two are the maintainer's.
enum CiMachine { linux, windows, macos }

/// Why a job stays with GitHub.
enum CiHosted {
  /// Signs, or builds what is then signed and published: the keys are secrets
  /// of the repository, and what people install is built in one known place.
  release,

  /// Writes outside the run with a credential of the repository: releases,
  /// pages, packages, R2, the feedback service, a push to develop.
  publish,

  /// Is about the workflow run itself: plans its jobs, sums them up, cancels
  /// runs, fills or empties the Actions cache, hands the next job its input.
  run,

  /// Asks GitHub about the pull request and answers for who may merge.
  permission,

  /// Needs what our machines do not have.
  machine,

  /// Started by hand, a few times a year: it never fills the queue.
  manual,
}

/// The line of one job.
class CiPlacement {
  /// Ours, on any of [on]. [status]: the commit status its green is written
  /// as. Null: not built yet, the hosted job still does all of it, and [note]
  /// says in which stage it comes.
  const CiPlacement.ours(this.on, {this.status, this.note = ''}) : why = null;

  const CiPlacement.hosted(CiHosted this.why, this.note)
    : on = const <CiMachine>{},
      status = null;

  /// Empty for a hosted one.
  final Set<CiMachine> on;
  final CiHosted? why;
  final String? status;
  final String note;
}

const Set<CiMachine> _linux = <CiMachine>{CiMachine.linux};
const Set<CiMachine> _windows = <CiMachine>{CiMachine.windows};
const Set<CiMachine> _macos = <CiMachine>{CiMachine.macos};

/// The stages of docs/agent/ci.md.
const String _full = '二期：develop 全量。GitHub 侧已会验签，主人电脑领活、签名还没接';
const String _checks = '三期：独立检查';
const String _desktop = '四期：主人的 Windows / Mac';

const CiPlacement _packages = CiPlacement.hosted(CiHosted.release, '产物要签名、要发布');

/// `<workflow>/<job>`. The `_build-*.yml` are placed where they are called: the
/// same build is a check in one workflow and a package in another.
const Map<String, CiPlacement> kCiJobPlacement = <String, CiPlacement>{
  // ---- a pull request's checks
  'main.yml/plan': CiPlacement.hosted(CiHosted.run, '定本次跑哪些 job'),
  'main.yml/host-test-libs': CiPlacement.hosted(CiHosted.run, '编给后面分片用'),
  'main.yml/browser-extension': CiPlacement.ours(
    _linux,
    status: '$kExtensionJob/<i>-of-<n>',
  ),
  'main.yml/package-tests': CiPlacement.ours(
    _linux,
    status: '$kPackageJob/<i>-of-<n>',
  ),
  'main.yml/build': CiPlacement.ours(_linux, note: _checks),
  'main.yml/unit-tests': CiPlacement.ours(
    _linux,
    status: 'unit-tests/<i>-of-<n>',
  ),
  'main.yml/affected-tests': CiPlacement.ours(
    _linux,
    status: '$kAffectedJob/<i>-of-<n>',
  ),
  'main.yml/merge-permission': CiPlacement.hosted(
    CiHosted.permission,
    '读作者与标签',
  ),
  'main.yml/ci-failure': CiPlacement.hosted(CiHosted.run, '汇总别的 job'),
  'main.yml/ci-required': CiPlacement.hosted(CiHosted.run, '汇总别的 job'),
  'history-guard.yml/no-old-history': CiPlacement.ours(_linux, note: _checks),
  'pr-merge-gate.yml/author-allowlist': CiPlacement.hosted(
    CiHosted.permission,
    '名单内作者跳过',
  ),
  'cache-cleanup.yml/cleanup': CiPlacement.hosted(CiHosted.run, '删 PR 的缓存'),

  // ---- one part of the tree
  'ci-config-gate.yml/guards': CiPlacement.ours(_linux, note: _checks),
  'leaderboard-worker.yml/test': CiPlacement.ours(_linux, note: _checks),
  'server-gate.yml/server': CiPlacement.ours(_linux, note: _checks),
  'server-docker.yml/image': CiPlacement.hosted(
    CiHosted.machine,
    '要 Docker 守护进程，云机和主人电脑都不保证有',
  ),
  'native-compute-gate.yml/android': CiPlacement.ours(_linux, note: _checks),
  'native-compute-gate.yml/rust-tests': CiPlacement.ours(_linux, note: _checks),
  'native-compute-gate.yml/subtitle-parity-arm64': CiPlacement.ours(
    _macos,
    note: _desktop,
  ),
  'native-fsrs-gate.yml/android': CiPlacement.ours(_linux, note: _checks),
  'native-fsrs-gate.yml/rust-tests': CiPlacement.ours(<CiMachine>{
    CiMachine.linux,
    CiMachine.windows,
    CiMachine.macos,
  }, note: _desktop),
  'native-fsrs-gate.yml/rust-tests-id-audit': CiPlacement.ours(
    _linux,
    note: _checks,
  ),
  'native-fushidicts-gate.yml/ctest-msvc': CiPlacement.ours(
    _windows,
    note: _desktop,
  ),
  'native-fushidicts-gate.yml/ctest-gcc': CiPlacement.ours(
    _linux,
    note: _checks,
  ),
  'native-galgame-gate.yml/guards': CiPlacement.ours(_linux, note: _checks),
  'native-music-gate.yml/rust-tests': CiPlacement.ours(_linux, note: _checks),
  'native-p2p-gate.yml/android': CiPlacement.ours(_linux, note: _checks),
  'native-rwkv-gate.yml/rust-tests': CiPlacement.ours(<CiMachine>{
    CiMachine.linux,
    CiMachine.macos,
  }, note: _desktop),
  'native-rwkv-gate.yml/android': CiPlacement.ours(_linux, note: _checks),
  'native-shell-thumbs-gate.yml/windows-tests': CiPlacement.ours(
    _windows,
    note: _desktop,
  ),
  'native-torrent-gate.yml/bridge-linux': CiPlacement.ours(
    _linux,
    note: _checks,
  ),
  'native-torrent-gate.yml/android-arm64': CiPlacement.ours(
    _linux,
    note: _checks,
  ),
  'native-web-core-gate.yml/android': CiPlacement.ours(_linux, note: _checks),
  'native-web-core-gate.yml/rust-tests': CiPlacement.ours(
    _linux,
    note: _checks,
  ),
  'rwkv-train.yml/rwkv-train': CiPlacement.ours(_windows, note: _desktop),
  'golden-tests.yml/goldens': CiPlacement.ours(_windows, note: _desktop),
  'build-multiplatform.yml/changes': CiPlacement.hosted(
    CiHosted.run,
    '定本次跑哪些 job',
  ),
  'build-multiplatform.yml/android': CiPlacement.ours(_linux, note: _checks),
  'build-multiplatform.yml/linux-server': CiPlacement.ours(
    _linux,
    note: _checks,
  ),
  'build-multiplatform.yml/windows': CiPlacement.ours(_windows, note: _desktop),
  'build-multiplatform.yml/macos': CiPlacement.ours(_macos, note: _desktop),
  'build-multiplatform.yml/ios': CiPlacement.ours(_macos, note: _desktop),

  // ---- after the merge
  'release.yml/host-test-libs': CiPlacement.hosted(CiHosted.run, '编给后面分片用'),
  'release.yml/suite-timings-pick': CiPlacement.hosted(
    CiHosted.run,
    '选分片用的耗时表',
  ),
  'release.yml/tests': CiPlacement.ours(_linux, note: _full),
  'release.yml/suite-timings': CiPlacement.hosted(CiHosted.run, '合并分片的耗时'),
  'release.yml/stop-release': CiPlacement.hosted(
    CiHosted.run,
    '测试红了就撤掉这次发版剩下的构建',
  ),
  'release.yml/build': _packages,
  'release.yml/publish-android': CiPlacement.hosted(CiHosted.publish, '发布 APK'),
  'release.yml/mark-publishable': CiPlacement.hosted(
    CiHosted.publish,
    '写 release-gate，再开桌面构建',
  ),
  'release.yml/publish-settings-catalog': CiPlacement.hosted(
    CiHosted.publish,
    '推到 update-manifest',
  ),
  'release-desktop.yml/windows': _packages,
  'release-desktop.yml/macos': _packages,
  'release-desktop.yml/linux': _packages,
  'release-desktop.yml/ios': _packages,
  'release-desktop.yml/flatpak-baseapp': _packages,
  'release-desktop.yml/release-gate': CiPlacement.hosted(
    CiHosted.run,
    '读 release-gate 决定发不发',
  ),
  'release-desktop.yml/testflight': CiPlacement.hosted(
    CiHosted.publish,
    '上传 TestFlight',
  ),
  'release-desktop.yml/publish': CiPlacement.hosted(CiHosted.publish, '发布安装包'),
  'release-server.yml/plan': CiPlacement.hosted(CiHosted.run, '定发不发'),
  'release-server.yml/channel': CiPlacement.hosted(CiHosted.run, '定通道'),
  'release-server.yml/linux': _packages,
  'release-server.yml/windows': _packages,
  'release-server.yml/publish': CiPlacement.hosted(CiHosted.publish, '发布服务端'),
  'release-server.yml/docker': CiPlacement.hosted(CiHosted.publish, '推镜像'),
  'supersede-develop-releases.yml/supersede': CiPlacement.hosted(
    CiHosted.run,
    '撤没人要的 run、删缓存；主人电脑每 10 分钟也撤一遍',
  ),
  'feedback-link.yml/link': CiPlacement.hosted(CiHosted.publish, '写反馈服务'),
  'bug-feedback-sync.yml/sync': CiPlacement.hosted(CiHosted.publish, '写反馈服务'),
  'bug-number-settle.yml/settle': CiPlacement.hosted(
    CiHosted.publish,
    '推 develop',
  ),
  'sched-generation-settle.yml/settle': CiPlacement.hosted(
    CiHosted.publish,
    '推 develop',
  ),
  'actions-cache-warm.yml/rwkv-weights': CiPlacement.hosted(
    CiHosted.run,
    '写 Actions 缓存',
  ),
  'actions-cache-warm.yml/android-arm64-libs': CiPlacement.hosted(
    CiHosted.run,
    '写 Actions 缓存',
  ),
  'native-cache-warm.yml/changes': CiPlacement.hosted(
    CiHosted.run,
    '定本次跑哪些 job',
  ),
  'native-cache-warm.yml/linux': CiPlacement.hosted(
    CiHosted.run,
    '写 Actions 缓存',
  ),
  'native-cache-warm.yml/macos': CiPlacement.hosted(
    CiHosted.run,
    '写 Actions 缓存',
  ),
  'native-cache-warm.yml/windows': CiPlacement.hosted(
    CiHosted.run,
    '写 Actions 缓存',
  ),
  'mirror-releases.yml/mirror': CiPlacement.hosted(CiHosted.publish, '写 R2'),
  'mirror-releases.yml/official-manifest': CiPlacement.hosted(
    CiHosted.publish,
    '起正式清单的发布',
  ),

  // ---- on a clock
  'dev-activity.yml/update-dev-activity': CiPlacement.hosted(
    CiHosted.publish,
    '推 develop',
  ),
  'star-history.yml/update-star-history': CiPlacement.hosted(
    CiHosted.publish,
    '推 develop',
  ),
  'ui-libs-upgrade-watch.yml/watch': CiPlacement.hosted(
    CiHosted.publish,
    '开升级 PR',
  ),

  // ---- by hand, or once for a new version
  'ffmpeg-unified-mobile.yml/android': CiPlacement.hosted(
    CiHosted.release,
    '编随包发布的库',
  ),
  'ffmpeg-unified-mobile.yml/macos': CiPlacement.hosted(
    CiHosted.release,
    '编随包发布的库',
  ),
  'ffmpeg-unified-mobile.yml/ios': CiPlacement.hosted(
    CiHosted.release,
    '编随包发布的库',
  ),
  'flutter-engine-android.yml/plan': CiPlacement.hosted(CiHosted.manual, '编引擎'),
  'flutter-engine-android.yml/build': CiPlacement.hosted(
    CiHosted.manual,
    '编引擎',
  ),
  'flutter-engine-android.yml/publish': CiPlacement.hosted(
    CiHosted.publish,
    '发布引擎',
  ),
  'libplacebo-win.yml/build': CiPlacement.hosted(CiHosted.manual, '编随包发布的库'),
  'leaderboard-worker-deploy.yml/deploy': CiPlacement.hosted(
    CiHosted.publish,
    '部署 Worker',
  ),
  'publish-official-manifest.yml/publish': CiPlacement.hosted(
    CiHosted.publish,
    '写正式清单',
  ),
};

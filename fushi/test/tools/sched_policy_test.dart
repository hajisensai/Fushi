// Contract of the compute scheduler's placement policy (tool/sched/
// sched_policy.dart): feasibility, fairness, best slot, hold-back, batch
// size, memory reservation, speculation, ETA and never-placeable reasons.
// See docs/specs/2026-11-30-compute-scheduler-redesign.md §3.3.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/test_flow/heavy_history.dart' show heavyBookFromPeaks;
import '../../tool/test_flow/heavy_project_ops.dart'
    show kHeavyProjectOperations;
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_protocol.dart'
    show schedUnitFromJson, schedUnitToJson;
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/dist_plan.dart'
    show
        DistPlatform,
        DistSpeed,
        distAnalyzeScopeParent,
        distGuestToolTag,
        kDistGuestToolTags,
        kDistMemHeavySuiteMb,
        kDistTestBatchBaseMb;
import '../../tool/test_flow/heavy_budget.dart'
    show defaultHeavyBudgetMb, kLightSlotBase, kNativeSlotBase;

const String _flutter = '3.50.0';
const int _now = 1000000000000;
const int _sec = 1000000;

SchedNode _local({
  int slots = 3,
  int lightSlots = 2,
  int? memBudgetMb = 40000,
  double speed = 1.0,
  Set<String> capabilities = const <String>{},
  int foreignBookedMb = 0,
  int foreignSlots = 0,
  int? guestMost,
  bool attended = true,
}) => SchedNode(
  name: kSchedLocalNode,
  attended: attended,
  guestMost: guestMost,
  platform: DistPlatform.windows,
  capabilities: capabilities,
  slots: slots,
  lightSlots: lightSlots,
  memBudgetMb: memBudgetMb,
  speed: speed,
  foreignBookedMb: foreignBookedMb,
  foreignSlots: foreignSlots,
);

SchedNode _remote(
  String name, {
  DistPlatform platform = DistPlatform.linux,
  int slots = 2,
  double speed = 1.0,
  bool healthy = true,
  bool standby = false,
  bool ownPlatformOnly = false,
  String? flutterVersion = _flutter,
  Set<String> capabilities = const <String>{},
  Set<String> cannotPrepare = const <String>{},
  Map<int, String> warm = const <int, String>{},
  int? overheadMs,
  int? prepareMs,
  int? freshPrepareMs,
  int? loadMs,
  bool cloud = false,
  String? reserveWhy,
  bool? askable,
  bool coming = false,
  bool sparing = false,
  Set<int> busySlots = const <int>{},
  int? memBudgetMb,
  int? memRoomMb,
  Map<String, int> measuredMb = const <String, int>{},
  Set<String> guestWarm = const <String>{},
  bool guestProbePending = false,
}) => SchedNode(
  name: name,
  guestProbePending: guestProbePending,
  guestWarm: guestWarm,
  platform: platform,
  capabilities: capabilities,
  slots: slots,
  memBudgetMb: memBudgetMb,
  memRoomMb: memRoomMb,
  measuredMb: measuredMb,
  speed: speed,
  healthy: healthy,
  standby: standby,
  ownPlatformOnly: ownPlatformOnly,
  unhealthyWhy: healthy ? null : 'unreachable',
  flutterVersion: flutterVersion,
  cannotPrepare: cannotPrepare,
  warm: warm,
  overheadMs: overheadMs,
  prepareMs: prepareMs,
  freshPrepareMs: freshPrepareMs,
  loadMs: loadMs,
  cloud: cloud,
  reserveWhy: reserveWhy,
  askable: askable,
  coming: coming,
  sparing: sparing,
  busySlots: busySlots,
);

SchedUnit _u(
  int id,
  int weightMs, {
  Set<DistPlatform>? platforms,
  Set<String> capabilities = const <String>{},
}) => SchedUnit(
  id: id,
  path: 'test/s${id}_test.dart',
  weightMs: weightMs,
  platforms: platforms,
  capabilities: capabilities,
);

List<SchedUnit> _units(
  int count,
  int weightMs, {
  int from = 1,
  Set<DistPlatform>? platforms,
}) => <SchedUnit>[
  for (int i = 0; i < count; i++) _u(from + i, weightMs, platforms: platforms),
];

SchedJob _job(
  String id, {
  SchedJobKind kind = SchedJobKind.test,
  int submittedUs = 0,
  List<SchedUnit> pending = const <SchedUnit>[],
  int running = 0,
  int runningSpeculative = 0,
  bool localAllowed = true,
  bool remoteAllowed = false,
  Set<String>? nodes,
  Map<String, Set<int>> avoid = const <String, Set<int>>{},
  int memMb = 2000,
  int capMb = 12288,
  bool memMeasured = false,
  String? memScope,
  bool light = false,
  String? worktreeExclusive,
  String? localCopies,
  int copyPrepareMs = 90000,
  String? prepareKey,
  int? blockedSinceUs,
  List<SchedUnit> runningUnits = const <SchedUnit>[],
  Map<String, String> memShortWhy = const <String, String>{},
  Map<String, int> memShortUnits = const <String, int>{},
  Set<String> memShortCongested = const <String>{},
  SchedPriority priority = SchedPriority.normal,
  bool assistHosted = false,
  bool cloudOk = false,
  Set<SchedCloudProvider>? cloudProviders,
  bool quick = false,
  Set<String> guestTools = const <String>{},
  Duration? waitLeft,
}) => SchedJob(
  quick: quick,
  guestTools: guestTools,
  cloudOk: cloudOk,
  cloudProviders: cloudProviders,
  id: id,
  session: 's-$id',
  kind: kind,
  // A small one is a place in the order they came in, all of them just now.
  submittedUs: submittedUs < _now ~/ 2 ? _now + submittedUs : submittedUs,
  pending: pending,
  running: running,
  runningSpeculative: runningSpeculative,
  localAllowed: localAllowed,
  remoteAllowed: remoteAllowed,
  nodes: nodes,
  avoid: avoid,
  memMb: memMb,
  capMb: capMb,
  memMeasured: memMeasured,
  memScope: memScope,
  light: light,
  worktreeExclusive: worktreeExclusive == null
      ? null
      : SchedWorktree.of(worktreeExclusive),
  localCopies: localCopies == null ? null : SchedWorktree.of(localCopies),
  copyPrepareMs: copyPrepareMs,
  flutterVersion: _flutter,
  prepareKey: prepareKey,
  blockedSinceUs: blockedSinceUs,
  runningUnits: runningUnits,
  memShortWhy: memShortWhy,
  memShortUnits: memShortUnits,
  memShortCongested: memShortCongested,
  priority: priority,
  assistHosted: assistHosted,
  waitLeft: waitLeft,
);

SchedRunning _run(
  String task,
  String job,
  String node,
  int slot, {
  List<int> units = const <int>[999],
  int memMb = 2000,
  int startedUs = _now,
  required int estMs,
  bool light = false,
  String? worktreeExclusive,
  String? duplicateOf,
  SchedPreparing? preparing,
}) => SchedRunning(
  task: task,
  job: job,
  node: node,
  slot: slot,
  units: units,
  memMb: memMb,
  startedUs: startedUs,
  estMs: estMs,
  light: light,
  worktreeExclusive: worktreeExclusive == null
      ? null
      : SchedWorktree.of(worktreeExclusive),
  duplicateOf: duplicateOf,
  preparing: preparing,
);

SchedWorld _world(
  List<SchedNode> nodes,
  List<SchedJob> jobs, {
  List<SchedRunning> running = const <SchedRunning>[],
  int nowUs = _now,
}) => SchedWorld(nowUs: nowUs, nodes: nodes, jobs: jobs, running: running);

/// A single-unit build job only remote nodes may run.
SchedJob _remoteOne(
  String id,
  int weightMs, {
  Set<DistPlatform>? platforms,
  Set<String> capabilities = const <String>{},
  Map<String, Set<int>> avoid = const <String, Set<int>>{},
  Set<String>? nodes,
  String? prepareKey,
}) => _job(
  id,
  kind: SchedJobKind.build,
  pending: <SchedUnit>[
    _u(1, weightMs, platforms: platforms, capabilities: capabilities),
  ],
  localAllowed: false,
  remoteAllowed: true,
  avoid: avoid,
  nodes: nodes,
  prepareKey: prepareKey,
);

Set<String> _nodesOf(List<SchedPlacement> ps) => <String>{
  for (final SchedPlacement p in ps) p.node,
};

void main() {
  group('native work', () {
    SchedJob native({bool cloudOk = true}) => _job(
      'N',
      kind: SchedJobKind.native,
      pending: <SchedUnit>[
        _u(1, 60000, capabilities: const <String>{'cargo'}),
      ],
      remoteAllowed: true,
      cloudOk: cloudOk,
      light: true,
      memMb: 4096,
    );
    const Set<String> cargo = <String>{'cargo'};
    SchedNode cloud({
      Set<int> busySlots = const <int>{},
      Set<String> capabilities = cargo,
    }) => _remote(
      'cloud-1',
      slots: 1,
      cloud: true,
      capabilities: capabilities,
      busySlots: busySlots,
      // Slower than this machine in every way: that is not what decides.
      speed: 3,
      overheadMs: 120000,
      freshPrepareMs: 300000,
    );

    test('starts here at once: no slot, no memory, no lock to wait for', () {
      // Every slot taken, nothing left of the budget -- by a test run of the
      // same worktree, whose own preparation may be what compiles.
      final SchedNode full = _local(
        slots: 1,
        lightSlots: 0,
        memBudgetMb: 3000,
        foreignSlots: 1,
        foreignBookedMb: 3000,
        capabilities: cargo,
      );
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[full],
          <SchedJob>[_job('T', pending: _units(1, 1000)), native()],
        ),
      );
      expect(ps.map((SchedPlacement p) => p.job), <String>['N']);
      expect(ps.single.slot, greaterThanOrEqualTo(kNativeSlotBase));
    });

    test('goes to a cloud machine that is free, never waits for one', () {
      String? where(List<SchedNode> remotes, {bool cloudOk = true}) =>
          schedPlace(
            _world(
              <SchedNode>[_local(capabilities: cargo), ...remotes],
              <SchedJob>[native(cloudOk: cloudOk)],
            ),
          ).single.node;
      expect(where(<SchedNode>[cloud()]), 'cloud-1');
      expect(
        where(<SchedNode>[
          cloud(busySlots: const <int>{0}),
        ]),
        'local',
      );
      expect(where(<SchedNode>[cloud(capabilities: const {})]), 'local');
      expect(where(<SchedNode>[cloud()], cloudOk: false), 'local');
    });
  });

  group('cloud toolchains for portable project commands', () {
    const String id = '0123456789abcdef0123456789abcdef';
    SchedGuestWork work(String profile, String verb) => SchedGuestWork(
      repo: 'project-$profile-$id',
      verb: verb,
      dir: '',
      args: const <String>[],
    );
    SchedJob build(
      SchedGuestWork w, {
      String name = 'project',
      bool local = true,
      bool declare = true,
      Set<String>? only,
      int weight = 30000,
    }) => _job(
      name,
      kind: SchedJobKind.guest,
      pending: <SchedUnit>[
        _u(
          1,
          weight,
          capabilities: declare ? schedWorkNeeds(w) : const <String>{},
        ),
      ],
      remoteAllowed: true,
      localAllowed: local,
      nodes: only,
      cloudProviders: SchedCloudProvider.values.toSet(),
      guestTools: schedGuestCloudTools(w),
    );

    test(
      'every registered operation has probes and an independent local fallback',
      () {
        final Set<String> covered = <String>{};
        for (final MapEntry<String, Set<String>> family
            in kHeavyProjectOperations.entries) {
          for (final String verb in family.value) {
            final SchedGuestWork w = work(family.key, verb);
            final Set<String> needs = schedWorkNeeds(w);
            expect(needs, isNotEmpty, reason: verb);
            expect(needs, schedGuestCloudTools(w), reason: verb);
            final Set<String> tags = needs.map(distGuestToolTag).toSet();
            covered.addAll(tags);
            String where(Set<String> reported, {bool declare = true}) =>
                schedPlace(
                  _world(
                    <SchedNode>[
                      _local(),
                      _remote('ssh', capabilities: tags),
                      _remote('cloud-1', cloud: true, capabilities: reported),
                    ],
                    <SchedJob>[build(w, declare: declare)],
                  ),
                ).single.node;
            expect(where(tags), 'cloud-1', reason: verb);
            expect(
              where(needs),
              'local',
              reason: 'ordinary command names: $verb',
            );
            expect(
              where(const <String>{}, declare: false),
              'local',
              reason:
                  'the daemon also checks $verb without client declarations',
            );
            for (final String tag in tags) {
              expect(
                where(tags.difference(<String>{tag})),
                'local',
                reason: '$verb without $tag',
              );
            }
          }
        }
        expect(covered, kDistGuestToolTags);
      },
    );

    test(
      'what the reproduction needs binds other machines only: here the command runs as typed',
      () {
        for (final (String profile, String verb, String tool)
            in <(String, String, String)>[
              ('python', 'python-unittest', 'python3'),
              ('node', 'node-test', 'node'),
              ('npm', 'npm-test', 'node'),
              ('cargo', 'test', 'cargo'),
            ]) {
          final SchedGuestWork w = work(profile, verb);
          expect(schedWorkNeeds(w), <String>{tool}, reason: verb);
          final SchedNode here = _local(capabilities: const <String>{});
          final SchedNode bare = _remote(
            'cloud-1',
            cloud: true,
            capabilities: const <String>{},
          );
          final SchedNode fit = _remote(
            'cloud-1',
            cloud: true,
            capabilities: <String>{tool},
          );
          String where(List<SchedNode> nodes, SchedJob job) =>
              schedPlace(_world(nodes, <SchedJob>[job])).single.node;
          SchedOutlet outlet(List<SchedNode> nodes, SchedJob job) =>
              schedUnitOutlet(job, job.pending.single, nodes);

          final SchedJob anywhere = build(w);
          expect(outlet(<SchedNode>[here], anywhere).open, isTrue);
          expect(where(<SchedNode>[here, bare], anywhere), 'local');
          expect(where(<SchedNode>[here, fit], anywhere), 'cloud-1');
          // After a red run there, or with no way out of this machine.
          final SchedJob only = _job(
            'here',
            kind: SchedJobKind.guest,
            pending: anywhere.pending,
          );
          expect(outlet(<SchedNode>[here, fit], only).open, isTrue);
          expect(where(<SchedNode>[here, fit], only), 'local');
          final SchedJob away = build(w, local: false);
          final SchedOutlet none = outlet(<SchedNode>[here, bare], away);
          expect(none.never, contains('cloud-1: missing $tool'));
          expect(outlet(<SchedNode>[here, fit], away).open, isTrue);
          // A test of ours starts the program itself: it needs it here too.
          final SchedJob ours = _job('ours', pending: anywhere.pending);
          expect(outlet(<SchedNode>[here], ours).never, contains(tool));
        }
      },
    );

    test(
      'a missing SDK can be prepared on one healthy authorized cloud, never an offline or ordinary node',
      () {
        final SchedJob go = build(work('go', 'go-test'));
        final SchedJob gradle = build(work('gradle', 'gradlew-check'));
        final SchedNode first = _remote('cloud-1', cloud: true);
        final SchedNode other = _remote('codex-1', cloud: true);
        final SchedNode ready = _remote(
          'codex-2',
          cloud: true,
          capabilities: const <String>{'guest-go', 'guest-jdk'},
        );
        Map<String, Set<String>> hints(
          List<SchedNode> nodes,
          List<SchedJob> jobs,
        ) => schedGuestPreparations(
          _world(nodes, jobs),
          nodes.map((SchedNode n) => n.name).toSet(),
        );
        expect(
          hints(<SchedNode>[other, first], <SchedJob>[go, gradle]),
          <String, Set<String>>{
            'cloud-1': <String>{'go', 'jdk'},
          },
        );
        expect(
          hints(<SchedNode>[other, first, ready], <SchedJob>[go, gradle]),
          isEmpty,
        );
        expect(
          hints(
            <SchedNode>[
              _local(),
              _remote('ssh'),
              _remote('cloud-1', cloud: true, guestProbePending: true),
            ],
            <SchedJob>[go],
          ),
          isEmpty,
        );
        expect(
          hints(
            <SchedNode>[first],
            <SchedJob>[
              build(work('go', 'go-test'), only: <String>{'codex-1'}),
            ],
          ),
          isEmpty,
        );
        expect(
          hints(
            <SchedNode>[first],
            <SchedJob>[
              _job(
                'unapproved',
                kind: SchedJobKind.guest,
                guestTools: <String>{'go'},
                pending: _units(1, 120000),
                cloudOk: true,
                remoteAllowed: false,
              ),
            ],
          ),
          isEmpty,
        );
        expect(
          hints(
            <SchedNode>[first],
            <SchedJob>[build(work('cmake', 'cmake-test'))],
          ),
          isEmpty,
          reason: 'no supported installation for CMake itself',
        );
      },
    );

    test('a stale health record cannot grant work or source, but a cold '
        'worker can be asked to probe the queue', () {
      final SchedGuestWork w = work('dotnet', 'dotnet-test');
      final List<SchedJob> jobs = <SchedJob>[
        for (int i = 0; i < 4; i++)
          build(w, name: 'job$i', local: false, weight: 1200000),
      ];
      SchedNode cold(int index, {bool stale = false}) => _remote(
        'cloud-$index',
        cloud: true,
        slots: 1,
        healthy: stale,
        guestProbePending: true,
        capabilities: <String>{if (stale) 'guest-dotnet-sdk'},
      );
      final SchedNode stale = cold(1, stale: true);
      expect(schedFeasibleNodes(jobs.first, <SchedNode>[stale]), isEmpty);
      expect(schedRemoteCandidates(jobs.first, <SchedNode>[stale]), isEmpty);
      final SchedNode a = cold(1);
      final SchedNode b = cold(2);
      final SchedWorld coldWorld = _world(<SchedNode>[a, b], jobs);
      expect(schedPlace(coldWorld), isEmpty);
      expect(
        schedUnitOutlet(
          jobs.first,
          jobs.first.pending.single,
          coldWorld.nodes,
        ).never,
        isNull,
      );
      expect(schedWorthAsking(coldWorld, a, startMs: 210000), isTrue);
      expect(
        schedWorthAsking(
          schedExpecting(coldWorld, <String, int>{a.name: 210000}),
          b,
          startMs: 210000,
        ),
        isFalse,
        reason: 'one probe before scaling',
      );
      final SchedNode ready = _remote(
        'cloud-1',
        cloud: true,
        slots: 1,
        capabilities: const <String>{'guest-dotnet-sdk'},
      );
      expect(
        schedWorthAsking(
          _world(<SchedNode>[ready, b], jobs),
          b,
          startMs: 210000,
        ),
        isTrue,
      );
    });

    test(
      'only a wrapper can run with a JDK alone, worker lists still apply',
      () {
        final List<SchedNode> nodes = <SchedNode>[
          _local(),
          _remote(
            'cloud-1',
            cloud: true,
            capabilities: const <String>{'guest-jdk'},
          ),
          _remote(
            'codex-1',
            cloud: true,
            capabilities: const <String>{'guest-jdk', 'guest-gradle'},
          ),
        ];
        String run(String verb, {Set<String>? only}) => schedPlace(
          _world(nodes, <SchedJob>[build(work('gradle', verb), only: only)]),
        ).single.node;
        expect(run('gradlew-test'), 'cloud-1');
        expect(run('gradle-test'), 'codex-1');
        expect(
          run('gradle-build', only: <String>{'cloud-1', 'local'}),
          'local',
        );
        expect(run('gradlew-build', only: <String>{'local'}), 'local');
      },
    );
  });

  group('another repository\'s cargo', () {
    const Set<String> cargo = <String>{'cargo'};
    SchedJob guest(String id, {bool light = false, int submittedUs = 0}) =>
        _job(
          id,
          kind: SchedJobKind.guest,
          submittedUs: submittedUs,
          pending: <SchedUnit>[_u(1, 360000, capabilities: cargo)],
          remoteAllowed: !light,
          cloudOk: true,
          light: light,
          prepareKey: 'guest:r:lock',
          memMb: 8192,
        );
    // No Flutter version: it needs none.
    SchedNode cloud(String name, {Set<String> warm = const <String>{}}) =>
        _remote(
          name,
          slots: 1,
          cloud: true,
          capabilities: cargo,
          flutterVersion: null,
          speed: 3,
          guestWarm: warm,
        );
    final SchedNode here = _local(
      slots: 4,
      memBudgetMb: 60000,
      capabilities: cargo,
      guestMost: 2,
    );

    test('ETA keeps simulated guests booked when another slot frees first '
        '(BUG-6881)', () {
      final SchedWorld w = _world(
        <SchedNode>[here],
        <SchedJob>[for (int i = 0; i < 3; i++) guest('G$i', submittedUs: i)],
        running: <SchedRunning>[_run('a', 'A', 'local', 0, estMs: 1000)],
      );
      expect(schedEta(w, 'G2'), const Duration(minutes: 6));
    });

    test('ETA warms a guest only after a prior run with that lock '
        '(BUG-6881)', () {
      final SchedNode n = cloud('cloud-1');
      Duration? eta(String lock) => schedEta(
        _world(
          <SchedNode>[n],
          <SchedJob>[
            for (int i = 0; i < 3; i++)
              _job(
                'G$i',
                submittedUs: i,
                kind: SchedJobKind.guest,
                pending: _units(1, 10000),
                localAllowed: false,
                remoteAllowed: true,
                cloudOk: true,
                prepareKey: 'guest:r:${i == 0 ? 'a' : lock}',
              ),
          ],
        ),
        'G2',
      );
      // Two 10 s units at speed 3, plus one cold (240 s) and one warm
      // snapshot (20 s), or two cold snapshots for different dependencies.
      expect(eta('a'), const Duration(seconds: 320));
      expect(eta('b'), const Duration(seconds: 540));
      expect(n.guestWarm, isEmpty);
    });

    test('only the backlog needs a wake, including projected local bookings '
        '(BUG-6881)', () {
      final SchedNode away = _remote(
        'cloud-1',
        slots: 1,
        cloud: true,
        healthy: false,
        capabilities: cargo,
      );
      SchedWorld after(int count) => schedCloudDemand(
        _world(
          <SchedNode>[here, away],
          <SchedJob>[
            for (int i = 0; i < count; i++) guest('G$i', submittedUs: i),
            guest('light', light: true),
          ],
        ),
      );
      bool worth(SchedWorld world, SchedNode n) =>
          schedWorthAsking(world, n, startMs: 210000);
      expect(worth(after(2), away), isFalse);
      final SchedWorld w = after(3);
      expect(
        w.running.where((SchedRunning r) => r.guest && !r.light),
        hasLength(2),
      );
      expect(worth(w, away), isTrue);
      final SchedWorld cloudNow = schedCloudDemand(
        _world(
          <SchedNode>[here, cloud('cloud-2'), away],
          <SchedJob>[guest('G')],
        ),
      );
      expect(cloudNow.running.single.node, 'cloud-2');
      expect(worth(cloudNow, away), isFalse);
    });

    test('a guest uses its own cold start, warm dependencies and real slots '
        'when adding capacity (BUG-6881)', () {
      SchedNode machine(String name, {bool warm = false}) => _remote(
        name,
        cloud: true,
        slots: 1,
        healthy: name == 'cloud-1',
        capabilities: cargo,
        flutterVersion: null,
        guestWarm: <String>{if (warm) 'guest:r:lock'},
        freshPrepareMs: 900000,
        overheadMs: 300000,
      );
      final SchedNode next = machine('cloud-2');
      bool enoughToAsk({required bool warm}) {
        final SchedWorld w = _world(
          <SchedNode>[machine('cloud-1', warm: warm), next],
          <SchedJob>[
            for (int i = 0; i < 4; i++)
              _job(
                'G$i',
                kind: SchedJobKind.guest,
                localAllowed: false,
                remoteAllowed: true,
                cloudOk: true,
                prepareKey: 'guest:r:lock',
                pending: _units(1, 300000),
              ),
          ],
          running: <SchedRunning>[_run('a', 'A', 'cloud-1', 0, estMs: 1000)],
        );
        return schedWorthAsking(w, next, startMs: 210000);
      }

      // At 2 x (210 + 240) s: the new one does 450 s, the other
      // 659 s cold or 879 s warm. Only the latter can drain all 1200 s.
      expect(enoughToAsk(warm: false), isTrue);
      expect(enoughToAsk(warm: true), isFalse);

      bool asking(int most, {int count = 6, bool busy = false}) {
        final SchedWorld w = _world(
          <SchedNode>[
            _local(
              slots: 4,
              capabilities: cargo,
              memBudgetMb: 90000,
              guestMost: most,
            ),
            machine('cloud-3'),
            next,
          ],
          <SchedJob>[
            for (int i = 0; i < count; i++) guest('G$i', submittedUs: i),
          ],
          running: <SchedRunning>[
            if (busy)
              const SchedRunning(
                task: 't',
                job: 'other',
                node: 'local',
                slot: 0,
                units: <int>[1],
                memMb: 8192,
                startedUs: _now,
                estMs: 900000,
                guest: true,
              ),
          ],
        );
        return schedWorthAsking(
          schedExpecting(w, const <String, int>{'cloud-3': 210000}),
          next,
          startMs: 210000,
        );
      }

      expect(asking(1), isTrue);
      expect(asking(4), isFalse);
      expect(asking(1, count: 4), isFalse);
      expect(asking(1, count: 4, busy: true), isTrue);
    });

    test('goes to the cloud machine that has its dependencies, else to any, '
        'never to another remote', () {
      String where(List<SchedNode> remotes) => schedPlace(
        _world(<SchedNode>[here, ...remotes], <SchedJob>[guest('G')]),
      ).single.node;
      expect(where(<SchedNode>[cloud('cloud-1')]), 'cloud-1');
      expect(
        where(<SchedNode>[
          cloud('cloud-1'),
          cloud('cloud-2', warm: <String>{'guest:r:lock'}),
        ]),
        'cloud-2',
      );
      expect(where(<SchedNode>[_remote('mac', capabilities: cargo)]), 'local');
    });

    test('has so many places here and no more; what is over in seconds takes a '
        'light lane', () {
      final SchedWorld w = _world(
        <SchedNode>[here],
        <SchedJob>[
          for (int i = 0; i < 4; i++) guest('G$i', submittedUs: i),
          guest('L', light: true, submittedUs: 9),
        ],
      );
      final List<SchedPlacement> ps = schedPlace(w);
      expect(ps.map((SchedPlacement p) => p.job).toSet(), <String>{
        'G0',
        'G1',
        'L',
      });
      expect(
        ps.singleWhere((SchedPlacement p) => p.job == 'L').slot,
        greaterThanOrEqualTo(kLightSlotBase),
      );
      // One that runs already counts.
      expect(
        schedPlace(
          SchedWorld(
            nowUs: _now,
            nodes: <SchedNode>[here],
            jobs: w.jobs,
            running: <SchedRunning>[
              for (int i = 0; i < 2; i++)
                SchedRunning(
                  task: 't$i',
                  job: 'X$i',
                  node: kSchedLocalNode,
                  slot: i,
                  units: const <int>[1],
                  memMb: 8192,
                  startedUs: _now,
                  estMs: 60000,
                  guest: true,
                ),
            ],
          ),
        ).map((SchedPlacement p) => p.job),
        <String>['L'],
      );
    });
  });

  group('idle hosted assistance', () {
    test('foreground gets the free slot even after assist reserved memory', () {
      final ps = schedPlace(
        _world(
          [_local(slots: 1, memBudgetMb: 3000)],
          [
            _job(
              'assist',
              assistHosted: true,
              pending: _units(1, 1000),
              blockedSinceUs: _now - 600 * _sec,
            ),
            _job('active', submittedUs: 100, pending: _units(100, 10000)),
          ],
        ),
      );
      expect(ps.single.job, 'active');
    });
    test('idle capacity still runs assistance next to foreground', () {
      final ps = schedPlace(
        _world(
          [_local(slots: 2)],
          [
            _job('assist', assistHosted: true, pending: _units(50, 10000)),
            _job('active', pending: _units(1, 10000)),
          ],
        ),
      );
      expect(ps.map((p) => p.job), ['active', 'assist']);
    });
    test('only assistance stays at the probe budget on a warm remote', () {
      int batch(bool assist) => schedPlace(
        _world(
          [_remote('linux', slots: 1)],
          [
            _job(
              'test',
              assistHosted: assist,
              localAllowed: false,
              remoteAllowed: true,
              pending: _units(137, 10000),
            ),
          ],
        ),
      ).single.units.length;
      expect(batch(false), 24);
      expect(batch(true), 6);
    });
  });

  group('single-slot remote tail', () {
    List<int> first({
      List<int> weights = const <int>[28000, 11348, 3900, 1600],
      double speed = 1,
      int slots = 1,
      bool shared = false,
      bool second = false,
      int? limit,
    }) {
      final SchedJob job = _job(
        'tail',
        localAllowed: false,
        remoteAllowed: true,
        memShortUnits: <String, int>{if (limit != null) 'win': limit},
        pending: <SchedUnit>[
          for (int i = 0; i < weights.length; i++)
            _u(
              i + 1,
              weights[i],
              platforms: shared ? null : <DistPlatform>{DistPlatform.windows},
            ),
        ],
      );
      return schedPlace(
        _world(
          <SchedNode>[
            _remote(
              'win',
              platform: DistPlatform.windows,
              slots: slots,
              speed: speed,
            ),
            _remote(
              'mac',
              platform: DistPlatform.macos,
              busySlots: <int>{0},
              slots: 1,
            ),
            if (second)
              _remote(
                'win2',
                platform: DistPlatform.windows,
                slots: 1,
                busySlots: <int>{0},
              ),
          ],
          <SchedJob>[job],
        ),
      ).first.units;
    }

    test(
      'remote Windows replay: startup-heavy probes do not split the next four files',
      () {
        // Recorded (model weight, elapsed) milliseconds. Large batches followed
        // by short diagnostic runs on the same one-slot worker.
        final DistSpeed measured = DistSpeed();
        final DistSpeed raw = DistSpeed();
        for (final (int weight, int wall) in <(int, int)>[
          (239948, 219278),
          (262300, 158652),
          (127648, 97784),
          (6300, 69495),
          (11348, 99314),
          (11348, 97344),
          (1600, 69458),
          (1600, 100408),
        ]) {
          measured.record(
            wallMs: wall,
            weightMs:
                schedSpeedSampleMs(
                  SchedJobKind.test,
                  const SchedTestWork(package: 'fushi'),
                  <SchedUnit>[_u(1, weight)],
                ) ??
                0,
          );
          raw.record(wallMs: wall, weightMs: weight);
        }
        expect(raw.factor, greaterThan(40));
        expect(measured.factor, closeTo(0.75, 0.02));
        expect(first(speed: raw.factor), hasLength(1));
        expect(first(speed: measured.factor), <int>[1, 2, 3, 4]);
      },
    );

    test('coalesces only work pinned to the only eligible slot', () {
      expect(first(), <int>[1, 2, 3, 4]);
      expect(first(shared: true), hasLength(1));
      expect(first(second: true), hasLength(1));
      expect(first(slots: 2), hasLength(1));
    });
    test('respects the probe size, predicted wall time and memory ceiling', () {
      expect(first(speed: 6), hasLength(1));
      expect(first(weights: <int>[40000, 21000]), hasLength(1));
      expect(first(limit: 2), hasLength(2));
    });
  });

  group('a node its owner keeps for its own platform (BUG-6915)', () {
    final SchedNode mac = _remote(
      'mac',
      platform: DistPlatform.macos,
      ownPlatformOnly: true,
    );
    const Set<DistPlatform> macOnly = <DistPlatform>{DistPlatform.macos};
    const Set<DistPlatform> macOrWin = <DistPlatform>{
      DistPlatform.macos,
      DistPlatform.windows,
    };

    test('takes what only its platform can run', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[mac],
          <SchedJob>[_remoteOne('A', 1000, platforms: macOnly)],
        ),
      );
      expect(_nodesOf(ps), <String>{'mac'});
    });

    test('takes nothing another platform can run, even standing idle while '
        'the others are full', () {
      for (final Set<DistPlatform>? ps in <Set<DistPlatform>?>[
        null,
        macOrWin,
      ]) {
        expect(
          schedPlace(
            _world(
              <SchedNode>[mac],
              <SchedJob>[_remoteOne('A', 1000, platforms: ps)],
            ),
          ),
          isEmpty,
        );
      }
    });

    test('is no node of the config for such a unit', () {
      expect(schedNoConfiguredNode(_u(1, 1000), <SchedNode>[mac]), isTrue);
      expect(
        schedNoConfiguredNode(_u(1, 1000, platforms: macOnly), <SchedNode>[
          mac,
        ]),
        isFalse,
      );
    });
  });

  group('feasibility', () {
    test('schedFeasibleNodes: who may get a job snapshot ahead '
        '(the prefetch set)', () {
      final List<SchedNode> nodes = <SchedNode>[
        _local(),
        _remote('ok'),
        _remote('old', flutterVersion: '3.47.6'),
        _remote('down', healthy: false),
        _remote('nopub', cannotPrepare: const <String>{'pk'}),
        _remote('mac', platform: DistPlatform.macos),
        _remote('busy', slots: 1),
      ];
      final SchedJob job = _job(
        'j',
        pending: <SchedUnit>[
          _u(
            1,
            1000,
            platforms: const <DistPlatform>{
              DistPlatform.windows,
              DistPlatform.linux,
            },
          ),
        ],
        remoteAllowed: true,
        prepareKey: 'pk',
      );
      // Slots taken do not matter: only whether the job may ever go there.
      expect(schedFeasibleNodes(job, nodes), <String>{
        kSchedLocalNode,
        'ok',
        'busy',
      });
      expect(
        schedFeasibleNodes(
          _job(
            'k',
            pending: _units(1, 1000),
            remoteAllowed: true,
            nodes: const <String>{'ok'},
          ),
          nodes,
        ),
        <String>{'ok'},
      );
      expect(
        schedFeasibleNodes(_job('l', pending: _units(1, 1000)), nodes),
        <String>{kSchedLocalNode},
        reason: 'remote not allowed: no snapshot to push anywhere',
      );
    });

    test('unit platforms pin it to matching nodes', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[
            _local(),
            _remote('linux'),
            _remote('mac', platform: DistPlatform.macos),
          ],
          <SchedJob>[
            _job(
              'J',
              remoteAllowed: true,
              pending: <SchedUnit>[
                _u(1, 1000, platforms: <DistPlatform>{DistPlatform.macos}),
              ],
            ),
          ],
        ),
      );
      expect(ps.single.node, 'mac');
    });

    test(
      'a restricted SSH Windows worker still gets ordinary tests, never RM',
      () {
        final SchedJob job = _job(
          'windows',
          remoteAllowed: true,
          localAllowed: false,
          pending: <SchedUnit>[
            _u(
              1,
              1000,
              platforms: <DistPlatform>{DistPlatform.windows},
              capabilities: <String>{'windows-rm'},
            ),
            _u(2, 1000, platforms: <DistPlatform>{DistPlatform.windows}),
          ],
        );
        final SchedNode restricted = _remote(
          'win',
          platform: DistPlatform.windows,
        );
        final SchedNode desktop = _remote(
          'desktop',
          platform: DistPlatform.windows,
          capabilities: <String>{'windows-rm'},
        );
        expect(
          schedPlace(
            _world(<SchedNode>[restricted], <SchedJob>[job]),
          ).single.units,
          <int>[2],
        );
        expect(
          schedUnitOutlet(job, job.pending.first, <SchedNode>[
            restricted,
          ]).never,
          isNotNull,
        );
        expect(
          schedPlace(
            _world(<SchedNode>[desktop], <SchedJob>[job]),
          ).expand((SchedPlacement p) => p.units),
          unorderedEquals(<int>[1, 2]),
        );
      },
    );

    // BUG-6497: only Windows' nodes can lack it, so only they are asked: a
    // worker too old to say is out on Windows and in anywhere else.
    test('a capability of one platform is implied on the others', () {
      SchedNode node(String name, DistPlatform p, Set<String> has) =>
          _remote(name, platform: p, capabilities: has);
      String? at(List<SchedNode> nodes) => schedPlace(
        _world(nodes, <SchedJob>[
          _remoteOne('J', 1000, capabilities: <String>{'dir-links'}),
        ]),
      ).firstOrNull?.node;
      expect(at(<SchedNode>[node('w', DistPlatform.windows, {})]), isNull);
      expect(
        at(<SchedNode>[
          node('w', DistPlatform.windows, <String>{'dir-links'}),
        ]),
        'w',
      );
      expect(at(<SchedNode>[node('m', DistPlatform.macos, {})]), 'm');
      expect(at(<SchedNode>[node('l', DistPlatform.linux, {})]), 'l');
    });

    test('unit capabilities need a node that has them', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[
            _remote('a'),
            _remote('b', capabilities: <String>{'chrome'}),
          ],
          <SchedJob>[
            _remoteOne('J', 1000, capabilities: <String>{'chrome'}),
          ],
        ),
      );
      expect(ps.single.node, 'b');
    });

    test('unhealthy nodes take nothing', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[
            _remote('a', healthy: false),
            _remote('b', healthy: false),
          ],
          <SchedJob>[_remoteOne('J', 1000)],
        ),
      );
      expect(ps, isEmpty);
    });

    test('remote Flutter version must equal the job\'s, unknown excluded', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[
            _remote('a', flutterVersion: '3.49.0'),
            _remote('b', flutterVersion: null),
            _remote('c'),
          ],
          <SchedJob>[_remoteOne('J', 1000)],
        ),
      );
      expect(ps.single.node, 'c');
    });

    test('a node that failed to prepare the key is skipped', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[
            _remote('a', cannotPrepare: <String>{'k1'}),
            _remote('b'),
          ],
          <SchedJob>[_remoteOne('J', 1000, prepareKey: 'k1')],
        ),
      );
      expect(ps.single.node, 'b');
    });

    test('avoided units do not go back to that node', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_remote('a'), _remote('b')],
          <SchedJob>[
            _remoteOne(
              'J',
              1000,
              avoid: <String, Set<int>>{
                'a': <int>{1},
              },
            ),
          ],
        ),
      );
      expect(ps.single.node, 'b');
    });

    test('job.nodes limits the nodes', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_remote('a', speed: 0.1), _remote('b')],
          <SchedJob>[
            _remoteOne('J', 1000, nodes: <String>{'b'}),
          ],
        ),
      );
      expect(ps.single.node, 'b');
    });

    test('localAllowed / remoteAllowed gate local and remote nodes', () {
      final List<SchedNode> nodes = <SchedNode>[
        _local(speed: 0.1),
        _remote('a'),
      ];
      final SchedJob remoteOnly = _remoteOne('R', 1000);
      expect(
        schedPlace(_world(nodes, <SchedJob>[remoteOnly])).single.node,
        'a',
      );
      final SchedJob localOnly = _job(
        'L',
        kind: SchedJobKind.build,
        pending: <SchedUnit>[_u(1, 1000)],
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local(speed: 5), _remote('a')],
            <SchedJob>[localOnly],
          ),
        ).single.node,
        kSchedLocalNode,
      );
    });

    test('local memory budget: running + new booking must fit', () {
      final List<SchedRunning> running = <SchedRunning>[
        _run('x', 'X', kSchedLocalNode, 0, memMb: 8000, estMs: 60000),
      ];
      final List<SchedNode> nodes = <SchedNode>[_local(memBudgetMb: 10000)];
      expect(
        schedPlace(
          _world(nodes, <SchedJob>[
            _job('big', pending: <SchedUnit>[_u(1, 1000)], memMb: 4000),
          ], running: running),
        ),
        isEmpty,
      );
      expect(
        schedPlace(
          _world(nodes, <SchedJob>[
            _job('small', pending: <SchedUnit>[_u(1, 1000)], memMb: 2000),
          ], running: running),
        ).single.memMb,
        2000,
      );
    });

    test('another machine books what batches of the job\'s memory key '
        'measured there, else the kind\'s ceiling held to the node\'s budget '
        '-- never the client machine\'s number (2026-12-02: self-linux '
        'OOM-killed 36 of 64 full analyzes booked at the Windows 8 GB)', () {
      SchedNode linux({Map<String, int> measured = const <String, int>{}}) =>
          _remote(
            'L',
            memBudgetMb: defaultHeavyBudgetMb(16384),
            measuredMb: measured,
          );
      SchedJob analyze({bool localAllowed = false, String? scope}) => _job(
        'A',
        kind: SchedJobKind.analyze,
        pending: <SchedUnit>[_u(1, 1000)],
        localAllowed: localAllowed,
        remoteAllowed: true,
        memMb: 4096,
        capMb: 16384,
        memScope: scope,
      );
      expect(
        analyze().memMbOn(linux()),
        12288,
        reason: 'not measured: the 16384 ceiling, held to the 12288 budget',
      );
      expect(
        analyze().memMbOn(linux(measured: <String, int>{'analyze': 9984})),
        9984,
      );
      expect(
        analyze().memMbOn(linux(measured: <String, int>{'test': 3000})),
        12288,
        reason: 'per key',
      );
      expect(
        analyze(
          scope: 'fushi:0badc0de',
        ).memMbOn(linux(measured: <String, int>{'analyze:fushi': 14080})),
        12288,
        reason:
            'a part of an analyze is not the whole run: it does not take '
            'the whole run\'s measurement',
      );
      expect(
        analyze(scope: 'fushi').memKey,
        schedMemKey(SchedJobKind.analyze, 'fushi'),
      );
      expect(
        analyze().memMbOn(_local()),
        4096,
        reason: 'this machine: as sent',
      );
      final List<SchedRunning> small = <SchedRunning>[
        _run('t', 'T', 'L', 0, memMb: 2048, estMs: 600000),
      ];
      final SchedWorld beside = _world(
        <SchedNode>[_local(), linux()],
        <SchedJob>[analyze()],
        running: small,
      );
      expect(
        schedPlace(beside),
        isEmpty,
        reason:
            'the 4096 MB the client sent would fit; not measured there, it '
            'books the node\'s whole budget and waits to run there alone',
      );
      expect(schedWaits(beside, 'A').last.kind, SchedWaitKind.memory);
      final SchedPlacement alone = schedPlace(
        _world(<SchedNode>[_local(), linux()], <SchedJob>[analyze()]),
      ).single;
      expect((alone.node, alone.memMb), ('L', 12288));
      final SchedPlacement measured = schedPlace(
        _world(
          <SchedNode>[
            _local(),
            linux(measured: <String, int>{'analyze': 7936}),
          ],
          <SchedJob>[analyze()],
          running: small,
        ),
      ).single;
      expect((measured.node, measured.memMb), ('L', 7936));
      final SchedPlacement here = schedPlace(
        _world(
          <SchedNode>[_local(speed: 5), linux()],
          <SchedJob>[analyze(localAllowed: true)],
          running: small,
        ),
      ).single;
      expect((here.node, here.memMb), (kSchedLocalNode, 4096));
      expect(
        schedRemoteCapMb(16384, 16384),
        12288,
        reason: 'held to the node\'s limit, its budget',
      );
      expect(schedRemoteCapMb(12288, 65536), 12288);
      expect(schedRemoteCapMb(12288, null), 12288);
    });

    test('a remote node books against its own budget (2026-12-02: '
        'self-linux, 16 GB without swap, ran a full analyze next to a test '
        'batch and the OOM killer took the analysis server)', () {
      final SchedNode linux = _remote(
        'L',
        memBudgetMb: defaultHeavyBudgetMb(16384),
      );
      final List<SchedRunning> analyze = <SchedRunning>[
        _run('a', 'A', 'L', 0, memMb: 8192, estMs: 600000),
      ];
      SchedJob remoteTest(int memMb) => _job(
        'T',
        pending: <SchedUnit>[_u(1, 1000)],
        localAllowed: false,
        remoteAllowed: true,
        memMb: memMb,
        capMb: memMb,
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local(), linux],
            <SchedJob>[remoteTest(5120)],
            running: analyze,
          ),
        ),
        isEmpty,
        reason: 'slot #1 is free but 8192 + 5120 MB exceeds the budget',
      );
      final SchedPlacement small = schedPlace(
        _world(
          <SchedNode>[_local(), linux],
          <SchedJob>[remoteTest(1024)],
          running: analyze,
        ),
      ).single;
      expect((small.node, small.slot, small.memMb), ('L', 1, 1024));
      expect(
        schedPlace(
          _world(<SchedNode>[_local(), linux], <SchedJob>[remoteTest(12288)]),
        ).single.node,
        'L',
        reason: 'a booking of the whole budget fits an empty node',
      );
      expect(
        schedPlace(
          _world(<SchedNode>[_local(), linux], <SchedJob>[remoteTest(12800)]),
        ).single.memMb,
        12288,
        reason:
            'a ceiling past the limit, not measured: it books the whole '
            'budget and tries the node alone (its worker holds it to the '
            'budget and the peak is its measurement from then on)',
      );
      final SchedPlacement beside = schedPlace(
        _world(
          <SchedNode>[
            _local(),
            _remote(
              'L',
              memBudgetMb: defaultHeavyBudgetMb(16384),
              busySlots: <int>{1},
            ),
          ],
          <SchedJob>[remoteTest(12288)],
        ),
      ).single;
      expect(
        (beside.node, beside.slot),
        ('L', 0),
        reason:
            'a slot someone else holds is the worker\'s to judge by the '
            'machine\'s available memory, not a booking here',
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local(), _remote('L')],
            <SchedJob>[remoteTest(4096)],
            running: analyze,
          ),
        ).single.node,
        'L',
        reason: 'RAM unknown (no budget): slots only',
      );
    });

    test('a slot someone else holds is the worker\'s to judge: the node '
        'still takes a batch, unless its worker found it short (2026-12-02: '
        'self-mac / self-linux took nothing for 40 min beside another '
        'coordinator\'s slot)', () {
      final int budget = defaultHeavyBudgetMb(16384);
      SchedNode linux() =>
          _remote('L', memBudgetMb: budget, busySlots: <int>{0});
      SchedJob unmeasuredJob({String? short}) => _job(
        'T',
        pending: <SchedUnit>[_u(1, 1000), _u(2, 1000)],
        localAllowed: false,
        remoteAllowed: true,
        memMb: 5632,
        capMb: 12288,
        memShortWhy: <String, String>{if (short != null) 'L': short},
      );
      final SchedJob unmeasured = unmeasuredJob();
      final SchedPlacement p = schedPlace(
        _world(<SchedNode>[_local(), linux()], <SchedJob>[unmeasured]),
      ).single;
      expect((p.node, p.slot, p.memMb), ('L', 1, 12288));
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local(), linux()],
            <SchedJob>[unmeasuredJob(short: 'short')],
          ),
        ),
        isEmpty,
        reason: 'its worker just found the machine short: it rests',
      );
      expect(
        schedUnitOutlet(unmeasuredJob(short: 'short'), _u(1, 1000), <SchedNode>[
          _local(),
          linux(),
        ]).stalled,
        isNotNull,
        reason: 'waits, does not give up',
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[
              _local(),
              _remote('L', memBudgetMb: budget, slots: 3, busySlots: <int>{0}),
            ],
            <SchedJob>[unmeasured],
            running: <SchedRunning>[
              _run('t', 'T', 'L', 1, memMb: 12288, estMs: 600000),
            ],
          ),
        ),
        isEmpty,
        reason: 'one of its own running: its own booking counts as ever',
      );
      expect(
        schedRemoteNeedMb(measuredMb: null, memMb: 5632, capMb: 12288),
        5632,
      );
      expect(
        schedRemoteNeedMb(measuredMb: 7936, memMb: 5632, capMb: 12288),
        7936,
      );
      expect(
        schedRemoteNeedMb(measuredMb: null, memMb: 16384, capMb: 12288),
        12288,
      );
      expect(schedRemoteReserveMb(16384), 2048);
      expect(schedRemoteReserveMb(4096), 1024);
      expect(schedRemoteReserveMb(null), 1024);
      // The limit: the share, held to the RAM less what is kept free (the
      // most the worker could ever admit), and the ceiling held to it.
      expect(schedRemoteLimitMb(16384), defaultHeavyBudgetMb(16384));
      expect(schedRemoteLimitMb(16384, share: (num: 1, den: 1)), 14336);
      expect(schedRemoteLimitMb(16384, share: (num: 15, den: 16)), 14336);
      expect(schedRemoteLimitMb(4096, share: (num: 1, den: 1)), 3072);
      expect(schedRemoteCapMb(16384, 16384, share: (num: 1, den: 1)), 14336);
      expect(
        schedRemoteCapMb(
          12288,
          16384,
          share: (num: 1, den: 1),
          pastCapMb: 12288,
        ),
        14336,
      );
    });

    test('a job past a node\'s limit cannot run there, whatever its kind: '
        'it is not queued for it, not counted in its ETA, and the wait says '
        'so (2026-12-02: a 14 GB analyze queued 72 min for the 10 GB '
        'workers as "remote slots busy")', () {
      final int linuxBudget = defaultHeavyBudgetMb(16384);
      for (final SchedJobKind kind in SchedJobKind.values) {
        // Starts here at once, whatever it books ('native work').
        if (kind == SchedJobKind.native) continue;
        // Goes to no remote that is not a cloud machine.
        if (kind == SchedJobKind.guest) continue;
        final SchedJob big = _job(
          'B',
          kind: kind,
          pending: <SchedUnit>[_u(1, 1000)],
          remoteAllowed: true,
          memMb: 26000,
          capMb: 16384,
        );
        final List<SchedNode> nodes = <SchedNode>[
          _local(memBudgetMb: 49152),
          _remote(
            'M',
            memBudgetMb: linuxBudget,
            measuredMb: <String, int>{schedMemKey(kind, null): 14080},
          ),
          _remote('U', memBudgetMb: linuxBudget),
        ];
        expect(schedFeasibleNodes(big, nodes), <String>{
          kSchedLocalNode,
          'U',
        }, reason: '$kind: measured past the limit only');
        final SchedWorld busyHere = _world(
          nodes.take(2).toList(),
          <SchedJob>[big],
          running: <SchedRunning>[
            _run('x', 'X', kSchedLocalNode, 0, memMb: 30000, estMs: 60000),
          ],
        );
        expect(schedPlace(busyHere), isEmpty, reason: '$kind');
        final Map<String, SchedNodeWait> by = <String, SchedNodeWait>{
          for (final SchedNodeWait w in schedWaits(busyHere, 'B')) w.node: w,
        };
        expect(by[kSchedLocalNode]!.kind, SchedWaitKind.memory);
        expect(by['M']!.kind, SchedWaitKind.cannot);
        expect(by['M']!.why, 'its limit 12288 MB < the 14080 MB this needs');
        expect(
          schedEta(busyHere, 'B'),
          const Duration(seconds: 60),
          reason: '$kind: only this machine counts, once its run ends',
        );
      }
      final SchedJob nowhere = _job(
        'N',
        kind: SchedJobKind.analyze,
        pending: <SchedUnit>[_u(1, 1000)],
        remoteAllowed: true,
        memMb: 60000,
        capMb: 16384,
        memMeasured: true,
      );
      final List<SchedNode> nodes = <SchedNode>[
        _local(memBudgetMb: 49152),
        _remote(
          'L',
          memBudgetMb: linuxBudget,
          measuredMb: <String, int>{'analyze': 16000},
        ),
      ];
      expect(schedPlace(_world(nodes, <SchedJob>[nowhere])), isEmpty);
      final String? never = schedNeverPlaceable(nowhere, _u(1, 1000), nodes);
      expect(never, contains('local: its limit 49152 MB < the 60000 MB'));
      expect(never, contains('L: its limit 12288 MB < the 16000 MB'));
      expect(
        schedUnitOutlet(nowhere, _u(1, 1000), nodes).never,
        isNotNull,
        reason: 'handed back at once, not queued forever',
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local(memBudgetMb: 49152), _remote('L')],
            <SchedJob>[nowhere],
          ),
        ).single.node,
        'L',
        reason: 'RAM unknown: no limit known, slots only',
      );
    });

    test('a memory key never measured on a node books its prior there: '
        'the first enclosing key measured there, held to the budget, never '
        'a bar (a part of a split analyze -> its package -> the kind)', () {
      expect(schedMemKeyChain(SchedJobKind.analyze, 'fushi:0123abcd'), <String>[
        'analyze:fushi:0123abcd',
        'analyze:fushi',
        'analyze',
      ]);
      expect(schedMemKeyChain(SchedJobKind.test, null), <String>['test']);
      expect(
        distAnalyzeScopeParent('D:/wt/fushi'),
        isNull,
        reason: 'a drive letter is not a hash',
      );
      SchedJob part() => _job(
        'P',
        kind: SchedJobKind.analyze,
        pending: <SchedUnit>[_u(1, 1000)],
        remoteAllowed: true,
        memMb: 16384,
        capMb: 16384,
        memScope: 'fushi:0123abcd',
      );
      SchedNode node(Map<String, int> measured, {int budget = 15872}) =>
          _remote('L', memBudgetMb: budget, measuredMb: measured);
      expect(part().memMbOn(node(<String, int>{'analyze:fushi': 9000})), 9000);
      expect(
        part().memMbOn(node(<String, int>{'analyze': 8000})),
        8000,
        reason: 'the kind when the package is not measured either',
      );
      expect(
        part().memMbOn(
          node(<String, int>{
            'analyze:fushi': 9000,
            'analyze:fushi:0123abcd': 5000,
          }),
        ),
        5000,
        reason: 'its own measurement first',
      );
      expect(
        part().memMbOn(node(<String, int>{'analyze:fushi': 17000})),
        15872,
        reason: 'a prior is held to the budget',
      );
      expect(
        schedFeasibleNodes(part(), <SchedNode>[
          node(<String, int>{'analyze:fushi': 17000}),
        ]),
        <String>{'L'},
        reason:
            'a prior past the budget does not bar the node: the part '
            'itself may be far smaller',
      );
      expect(part().memMbOn(node(const <String, int>{})), 15872);
    });

    test('a key ended at the kind\'s ceiling on a node is held to the node\'s '
        'whole limit next time, not to that ceiling again', () {
      expect(schedRemoteCapMb(16384, 65536), 16384);
      expect(schedRemoteCapMb(16384, 65536, pastCapMb: 16384), 49152);
      expect(
        schedRemoteCapMb(16384, 65536, pastCapMb: 9000),
        16384,
        reason:
            'ended below the kind\'s ceiling: the node\'s own limit was '
            'what ended it',
      );
      expect(schedRemoteCapMb(16384, 19925, pastCapMb: 16384), 14848);
    });

    test('a ceiling end holds a key only when its batches are of one shape: '
        'an analyze scope, a build -- never a test, whose batches differ '
        '(review of #4794)', () {
      expect(schedMemKeyFixedShape('analyze'), isTrue);
      expect(schedMemKeyFixedShape('analyze:fushi:0123abcd'), isTrue);
      expect(schedMemKeyFixedShape('build'), isTrue);
      expect(schedMemKeyFixedShape('test'), isFalse);
      expect(schedMemKeyFixedShape('test:large:j4'), isFalse);
      expect(schedMemKeyFixedShape('itest'), isFalse);
    });

    test('schedRemoteCandidates: the other machines that could run the job '
        'at all -- healthy, Flutter known and equal, not measured past their '
        'budget, in its nodes -- whatever runs there now', () {
      SchedJob part({Set<String>? nodes}) => _job(
        'P',
        kind: SchedJobKind.analyze,
        pending: <SchedUnit>[_u(1, 1000)],
        remoteAllowed: true,
        localAllowed: false,
        memMb: 16384,
        capMb: 16384,
        memScope: 'fushi:0123abcd',
        nodes: nodes,
      );
      final List<SchedNode> nodes = <SchedNode>[
        _local(),
        _remote('ok', memBudgetMb: 12288),
        _remote('busy', memBudgetMb: 12288, busySlots: <int>{0, 1}),
        _remote(
          'past',
          memBudgetMb: 12288,
          measuredMb: <String, int>{'analyze:fushi:0123abcd': 13056},
        ),
        _remote('down', memBudgetMb: 12288, healthy: false),
        _remote('unprobed', memBudgetMb: 12288, flutterVersion: null),
        _remote('other', memBudgetMb: 12288, flutterVersion: '3.49.0'),
      ];
      expect(schedRemoteCandidates(part(), nodes), <String>{'ok', 'busy'});
      expect(
        schedRemoteCandidates(part(nodes: <String>{'busy'}), nodes),
        <String>{'busy'},
      );
      expect(schedRemoteCandidates(part(), <SchedNode>[_local()]), isEmpty);
    });

    test('this machine: a booking that is an estimate past the budget runs '
        'alone, a measured one past it cannot run here (a release build '
        'books 16384 and a pre-push --parallel 28672: on a 32 GB machine, '
        'budget 24576, the latter could never run)', () {
      SchedJob prePush({bool measured = false}) => _job(
        'P',
        kind: SchedJobKind.other,
        pending: <SchedUnit>[_u(1, 1000)],
        memMb: 28672,
        capMb: 28672,
        memMeasured: measured,
      );
      final SchedNode local = _local(memBudgetMb: defaultHeavyBudgetMb(32768));
      expect(prePush().memMbOn(local), 24576);
      expect(
        schedPlace(_world(<SchedNode>[local], <SchedJob>[prePush()])).single,
        isA<SchedPlacement>().having(
          (SchedPlacement p) => p.memMb,
          'memMb',
          24576,
        ),
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[local],
            <SchedJob>[prePush()],
            running: <SchedRunning>[
              _run('t', 'T', kSchedLocalNode, 0, memMb: 2048, estMs: 60000),
            ],
          ),
        ),
        isEmpty,
        reason: 'it waits for the machine to empty',
      );
      expect(
        schedNeverPlaceable(prePush(measured: true), _u(1, 1000), <SchedNode>[
          local,
        ]),
        contains('its limit 24576 MB < the 28672 MB this needs'),
      );
    });

    test('foreign bookings and slots count as taken', () {
      final SchedJob j = _job(
        'J',
        pending: <SchedUnit>[_u(1, 1000)],
        memMb: 2000,
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local(memBudgetMb: 10000, foreignBookedMb: 9000)],
            <SchedJob>[j],
          ),
        ),
        isEmpty,
      );
      expect(
        schedPlace(
          _world(<SchedNode>[_local(slots: 3, foreignSlots: 3)], <SchedJob>[j]),
        ),
        isEmpty,
      );
      final SchedJob huge = _job(
        'H',
        pending: <SchedUnit>[_u(1, 1000)],
        memMb: 50000,
        memMeasured: true,
      );
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local(memBudgetMb: 40000, foreignSlots: 1)],
            <SchedJob>[huge],
          ),
        ),
        isEmpty,
        reason: 'past the limit: cannot run here at all',
      );
      expect(
        schedPlace(
          _world(<SchedNode>[_local(slots: 3, foreignSlots: 2)], <SchedJob>[j]),
        ).single.slot,
        0,
      );
    });

    test('worktreeExclusive local tasks of one worktree never overlap', () {
      final List<SchedRunning> running = <SchedRunning>[
        _run(
          'x',
          'X',
          kSchedLocalNode,
          0,
          estMs: 60000,
          worktreeExclusive: 'A',
        ),
      ];
      final List<SchedNode> nodes = <SchedNode>[_local(), _remote('r')];
      SchedJob build(String id, String wx, {bool remote = false}) => _job(
        id,
        kind: SchedJobKind.build,
        pending: <SchedUnit>[_u(1, 1000)],
        worktreeExclusive: wx,
        remoteAllowed: remote,
      );
      expect(
        schedPlace(
          _world(nodes, <SchedJob>[build('a', 'A')], running: running),
        ),
        isEmpty,
      );
      expect(
        schedPlace(
          _world(nodes, <SchedJob>[build('b', 'B')], running: running),
        ).single.node,
        kSchedLocalNode,
      );
      expect(
        schedPlace(
          _world(nodes, <SchedJob>[
            build('c', 'A', remote: true),
          ], running: running),
        ).single.node,
        'r',
        reason: 'remote runs do not touch this worktree',
      );
    });

    group('a job with checkouts of its own (localCopies):', () {
      SchedRunning held(String worktree, {int estMs = 600000}) => _run(
        'x',
        'X',
        kSchedLocalNode,
        0,
        estMs: estMs,
        worktreeExclusive: worktree,
      );
      final List<SchedUnit> onlyHere = <SchedUnit>[
        for (int i = 0; i < 40; i++)
          _u(i, 60000, platforms: const <DistPlatform>{DistPlatform.windows}),
      ];
      SchedJob job(
        String id,
        List<SchedUnit> units, {
        bool remote = true,
        SchedPriority priority = SchedPriority.normal,
      }) => _job(
        id,
        pending: units,
        localCopies: 'A',
        remoteAllowed: remote,
        priority: priority,
      );
      Iterable<SchedPlacement> here(SchedWorld w) =>
          schedPlace(w).where((SchedPlacement p) => p.node == kSchedLocalNode);

      test('what only this machine can run goes on in every free slot, as '
          'the memory allows (2026-12-25: 117 jobs of over 200 files, never '
          'two batches of one here at once)', () {
        final SchedWorld busy = _world(
          <SchedNode>[_local(), _remote('r')],
          <SchedJob>[job('a', onlyHere), job('b', onlyHere)],
          running: <SchedRunning>[held('A')],
        );
        expect(here(busy), hasLength(2));
        // One of them in the worktree itself when nothing holds it.
        expect(
          here(_world(busy.nodes, <SchedJob>[job('a', onlyHere)])),
          hasLength(greaterThan(1)),
        );
        // The memory budget is as before: 2000 MB each.
        expect(
          here(
            _world(
              <SchedNode>[_local(memBudgetMb: 4000), _remote('r')],
              busy.jobs,
              running: busy.running,
            ),
          ),
          hasLength(1),
        );
      });

      test('what another machine may run is left to it, busy or not', () {
        final List<SchedUnit> anywhere = <SchedUnit>[
          for (int i = 0; i < 40; i++) _u(i, 60000),
        ];
        final List<SchedRunning> running = <SchedRunning>[
          held('A'),
          _run('y', 'Y', 'r', 0, estMs: 60000),
          _run('z', 'Z', 'r', 1, estMs: 60000),
        ];
        SchedWorld w(SchedNode r) => _world(
          <SchedNode>[_local(), r],
          <SchedJob>[job('a', anywhere)],
          running: running,
        );
        expect(here(w(_remote('r'))), isEmpty);
        expect(
          schedWaits(
            w(_remote('r')),
            'a',
          ).singleWhere((SchedNodeWait x) => x.node == kSchedLocalNode).why,
          contains('left to r'),
        );
        expect(
          here(w(_remote('r', healthy: false))),
          hasLength(2),
          reason: 'nobody else can',
        );
      });

      test("a platform's own is left to another machine of it only while "
          'that has a free slot', () {
        SchedWorld w(List<SchedRunning> there) => _world(
          <SchedNode>[
            _local(),
            _remote('win', platform: DistPlatform.windows, slots: 1),
          ],
          <SchedJob>[job('a', onlyHere)],
          running: <SchedRunning>[held('A'), ...there],
        );
        expect(
          here(w(<SchedRunning>[_run('y', 'Y', 'win', 0, estMs: 600000)])),
          hasLength(2),
        );
        expect(
          schedPlace(
            w(const <SchedRunning>[]),
          ).map((SchedPlacement p) => p.node),
          contains('win'),
        );
      });

      test('nothing starts apart that the batch running here is through '
          'with before a checkout is ready', () {
        final List<SchedUnit> few = <SchedUnit>[
          _u(1, 2000, platforms: const <DistPlatform>{DistPlatform.windows}),
        ];
        SchedWorld w(int leftMs) => _world(
          <SchedNode>[_local()],
          <SchedJob>[job('a', few, remote: false)],
          running: <SchedRunning>[
            _run(
              'x',
              'a',
              kSchedLocalNode,
              0,
              estMs: leftMs,
              worktreeExclusive: 'A',
            ),
          ],
        );
        expect(here(w(5000)), isEmpty);
        expect(here(w(300000)), hasLength(1));
      });

      test('the jobs of one worktree count together: each alone would be '
          'done sooner one after the other (the groups of a merge gate)', () {
        SchedJob group(int g) => _job(
          'g$g',
          pending: <SchedUnit>[
            for (int i = 0; i < 3; i++)
              _u(
                i,
                60000,
                platforms: const <DistPlatform>{DistPlatform.windows},
              ),
          ],
          localCopies: 'A',
          copyPrepareMs: 380000,
        );
        Iterable<SchedPlacement> of(int groups) => here(
          _world(
            <SchedNode>[_local()],
            <SchedJob>[for (int g = 0; g < groups; g++) group(g)],
            running: <SchedRunning>[held('A', estMs: 60000)],
          ),
        );
        expect(of(1), isEmpty);
        expect(of(9), hasLength(2));
      });

      test('the batch in the worktree holds it, against a job that has to '
          'run there too', () {
        final SchedJob build = _job(
          'c',
          kind: SchedJobKind.build,
          pending: <SchedUnit>[_u(1, 1000)],
          worktreeExclusive: 'A',
        );
        expect(
          here(
            _world(
              <SchedNode>[_local()],
              <SchedJob>[
                job('a', onlyHere, remote: false, priority: SchedPriority.gate),
                build,
              ],
            ),
          ).map((SchedPlacement p) => p.job),
          isNot(contains('c')),
        );
        final SchedWorktree a = SchedWorktree.of('A');
        expect(schedWorktreeHeld(null, a, const <SchedWorktree?>[null]), a);
        expect(schedWorktreeHeld(null, a, <SchedWorktree?>[a]), isNull);
        expect(schedWorktreeHeld(a, null, <SchedWorktree?>[a]), a);
      });
    });

    test('one checkout spelled two ways is one worktree (2026-11-30: a '
        r'lease sent D:\..., a job D:/..., and both wrote build/)', () {
      final String root = Directory.systemTemp.createTempSync('sched-wx-').path;
      addTearDown(() => Directory(root).deleteSync(recursive: true));
      final String back = root.replaceAll('/', Platform.pathSeparator);
      final String slash = '${root.replaceAll(r'\', '/')}/';
      expect(SchedWorktree.of(back), SchedWorktree.of(slash));
      final SchedWorld w = _world(
        <SchedNode>[_local(slots: 4)],
        <SchedJob>[
          _job(
            'job',
            pending: <SchedUnit>[_u(1, 1000)],
            worktreeExclusive: slash,
          ),
        ],
        running: <SchedRunning>[
          _run(
            't1',
            'lease',
            kSchedLocalNode,
            0,
            estMs: 600000,
            worktreeExclusive: back,
          ),
        ],
      );
      expect(schedPlace(w), isEmpty);
    });

    test('light jobs take a light lane first, then a regular slot', () {
      final SchedJob analyze = _job(
        'An',
        kind: SchedJobKind.analyze,
        pending: <SchedUnit>[_u(1, 60000)],
        light: true,
      );
      final SchedPlacement lane = schedPlace(
        _world(<SchedNode>[_local()], <SchedJob>[analyze]),
      ).single;
      expect(lane.light, isTrue);
      expect(lane.slot, kLightSlotBase);
      final List<SchedRunning> lanesFull = <SchedRunning>[
        _run('l0', 'X', kSchedLocalNode, kLightSlotBase, estMs: 1, light: true),
        _run(
          'l1',
          'X',
          kSchedLocalNode,
          kLightSlotBase + 1,
          estMs: 1,
          light: true,
        ),
      ];
      final SchedPlacement regular = schedPlace(
        _world(<SchedNode>[_local()], <SchedJob>[analyze], running: lanesFull),
      ).single;
      expect(regular.light, isFalse);
      expect(regular.slot, 0);
    });

    test('non-light jobs never use light lanes', () {
      final List<SchedRunning> regularFull = <SchedRunning>[
        for (int i = 0; i < 3; i++)
          _run('r$i', 'X', kSchedLocalNode, i, estMs: 60000),
      ];
      expect(
        schedPlace(
          _world(
            <SchedNode>[_local()],
            <SchedJob>[
              _job('J', pending: <SchedUnit>[_u(1, 1000)]),
            ],
            running: regularFull,
          ),
        ),
        isEmpty,
      );
    });
  });

  group('fairness', () {
    test('the job with fewer running batches goes first', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local()],
          <SchedJob>[
            _job('A', pending: <SchedUnit>[_u(1, 10000)], running: 2),
            _job('B', submittedUs: 5, pending: _units(10, 10000)),
          ],
          running: <SchedRunning>[
            _run('a0', 'A', kSchedLocalNode, 0, estMs: 60000),
            _run('a1', 'A', kSchedLocalNode, 1, estMs: 60000),
          ],
        ),
      );
      expect(ps.single.job, 'B');
    });

    test('then the least pending weight', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(slots: 1)],
          <SchedJob>[
            _job('A', pending: <SchedUnit>[_u(1, 100000)]),
            _job('B', submittedUs: 1, pending: <SchedUnit>[_u(1, 10000)]),
          ],
        ),
      );
      expect(ps.single.job, 'B');
    });

    test('then the earliest submission', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(slots: 1)],
          <SchedJob>[
            _job('A', submittedUs: 9, pending: <SchedUnit>[_u(1, 10000)]),
            _job('B', submittedUs: 1, pending: <SchedUnit>[_u(1, 10000)]),
          ],
        ),
      );
      expect(ps.single.job, 'B');
    });

    test('a big job does not starve a later small one', () {
      // Freed slot while the big job holds one: the newcomer gets it.
      final List<SchedPlacement> freed = schedPlace(
        _world(
          <SchedNode>[_local(slots: 2)],
          <SchedJob>[
            _job('big', pending: _units(50, 10000), running: 1),
            _job('late', submittedUs: 100, pending: _units(60, 10000)),
          ],
          running: <SchedRunning>[
            _run('b0', 'big', kSchedLocalNode, 0, estMs: 60000),
          ],
        ),
      );
      expect(freed.single.job, 'late');
      // From scratch on four slots the two interleave.
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(slots: 4)],
          <SchedJob>[
            _job('big', pending: _units(100, 10000)),
            _job(
              'small',
              submittedUs: 100,
              pending: _units(3, 10000, from: 500),
            ),
          ],
        ),
      );
      expect(ps.length, 4);
      expect(ps[0].job, 'small', reason: 'less pending weight');
      expect(ps[1].job, 'big');
      expect(ps.where((SchedPlacement p) => p.job == 'small').length, 2);
    });
  });

  group('small jobs of somebody writing code before the gate:', () {
    const SchedPriority gate = SchedPriority.gate;
    SchedJob build(
      String id, {
      required int from,
      int units = 3,
      SchedPriority priority = SchedPriority.normal,
      bool quick = false,
      int memMb = 2000,
      int? blockedSinceUs,
    }) => _job(
      id,
      kind: SchedJobKind.build,
      submittedUs: from,
      pending: _units(units, 60000, from: from),
      priority: priority,
      quick: quick,
      memMb: memMb,
      blockedSinceUs: blockedSinceUs,
    );
    List<SchedPlacement> place(
      List<SchedJob> jobs, {
      required int leftMs,
      SchedNode? node,
      List<SchedRunning> running = const <SchedRunning>[],
    }) => schedPlace(
      _world(<SchedNode>[node ?? _local(slots: 2)], jobs, running: running),
      extras: SchedWorldExtras(quickLeftHereMs: leftMs),
    );
    List<(String, bool)> order(List<SchedPlacement> ps) => <(String, bool)>[
      for (final SchedPlacement p in ps) (p.job, p.ahead),
    ];
    final SchedJob n = build('N', from: 100);
    final SchedJob g = build('G', from: 200, priority: gate);
    final SchedJob q = build('Q', from: 300, quick: true);

    test(
      'first while their share lasts, then between the gate and the rest',
      () {
        expect(
          order(place(<SchedJob>[n, g, q], leftMs: 600000)),
          <(String, bool)>[('Q', true), ('Q', true)],
        );
        expect(
          order(place(<SchedJob>[n, g, q], leftMs: 1000)),
          <(String, bool)>[('Q', true), ('G', false)],
        );
        expect(order(place(<SchedJob>[n, g, q], leftMs: 0)), <(String, bool)>[
          ('G', false),
          ('G', false),
        ]);
        expect(
          order(
            place(<SchedJob>[
              n,
              build('G', from: 200, units: 1, priority: gate),
              q,
            ], leftMs: 0),
          ),
          <(String, bool)>[('G', false), ('Q', false)],
        );
      },
    );

    test('with no gate job waiting for the node nothing is counted', () {
      expect(order(place(<SchedJob>[n, q], leftMs: 0)), <(String, bool)>[
        ('Q', false),
        ('Q', false),
      ]);
    });

    test('the memory a waiting gate job is owed they take only within their '
        'share, and keep free for themselves only then', () {
      final SchedNode node = _local(slots: 3, memBudgetMb: 10000);
      final List<SchedRunning> running = <SchedRunning>[
        _run('n0', 'N0', kSchedLocalNode, 0, memMb: 5000, estMs: 60000),
      ];
      final SchedJob big = build('G', from: 200, priority: gate, memMb: 9000);
      final SchedJob small = build('Q', from: 300, units: 1, quick: true);
      expect(
        order(
          place(
            <SchedJob>[big, small],
            leftMs: 60000,
            node: node,
            running: running,
          ),
        ),
        <(String, bool)>[('Q', true)],
      );
      expect(
        place(<SchedJob>[big, small], leftMs: 0, node: node, running: running),
        isEmpty,
      );
      List<(String, bool)> both(int leftMs) => order(
        place(
          <SchedJob>[
            build('G', from: 200, units: 1, priority: gate, memMb: 4000),
            build(
              'Q',
              from: 300,
              quick: true,
              memMb: 9000,
              blockedSinceUs: _now - 3600 * _sec,
            ),
          ],
          leftMs: leftMs,
          node: node,
          running: running,
        ),
      );
      expect(both(0), <(String, bool)>[('G', false)]);
      expect(both(600000), isEmpty);
    });

    test('an analyze that needs all of a remote machine: nobody behind it '
        'gets the slot beside the last batch there', () {
      List<String> on({
        SchedPriority priority = SchedPriority.normal,
        bool quick = false,
        int leftMs = 0,
        int submittedUs = _now - _sec,
      }) => <String>[
        for (final SchedPlacement p in schedPlace(
          _world(
            <SchedNode>[
              _remote('mac', slots: 2, memBudgetMb: 15000, prepareMs: 1000),
            ],
            <SchedJob>[
              _job(
                'A',
                kind: SchedJobKind.analyze,
                pending: _units(1, 60000),
                memMb: 13000,
                capMb: 13000,
                memMeasured: true,
                localAllowed: false,
                remoteAllowed: true,
                submittedUs: submittedUs,
                priority: priority,
                quick: quick,
              ),
              _job(
                'T',
                pending: _units(9, 60000, from: 100),
                memMb: 6000,
                capMb: 6000,
                memMeasured: true,
                localAllowed: false,
                remoteAllowed: true,
                submittedUs: _now - 2 * _sec,
              ),
            ],
            running: <SchedRunning>[
              _run('t0', 'X', 'mac', 0, memMb: 6000, estMs: 60000),
            ],
          ),
          extras: SchedWorldExtras(quickLeftElsewhereMs: leftMs),
        ))
          p.job,
      ];
      expect(on(quick: true, leftMs: 60000), isEmpty);
      expect(on(priority: gate), isEmpty);
      expect(on(), <String>['T'], reason: 'an ordinary one not at once');
      expect(on(submittedUs: _now - 3600 * _sec), isEmpty);
    });

    test('a slot elsewhere is waited for only if it would be its own', () {
      List<String> nodes({required bool gateWaits}) => <String>[
        for (final SchedPlacement p in schedPlace(
          _world(
            <SchedNode>[
              _local(slots: 1, speed: 2),
              _remote('mac', slots: 1, prepareMs: 1000),
            ],
            <SchedJob>[
              _job(
                'A',
                kind: SchedJobKind.analyze,
                pending: _units(1, 60000),
                remoteAllowed: true,
              ),
              if (gateWaits)
                _job(
                  'G',
                  pending: _units(9, 60000, from: 100),
                  localAllowed: false,
                  remoteAllowed: true,
                  priority: gate,
                ),
            ],
            running: <SchedRunning>[_run('t0', 'X', 'mac', 0, estMs: 1000)],
          ),
        ))
          '${p.job} ${p.node}',
      ];
      expect(nodes(gateWaits: false), isEmpty);
      expect(nodes(gateWaits: true), <String>['A $kSchedLocalNode']);
    });

    test('a slot that is ready soon rather than one to get ready first', () {
      List<SchedPlacement> tests({required bool quick, int leftMs = 600000}) =>
          schedPlace(
            _world(
              <SchedNode>[
                _remote('cold', slots: 1, freshPrepareMs: 240000),
                _remote(
                  'warm',
                  slots: 1,
                  warm: const <int, String>{0: 'other'},
                  prepareMs: 6000,
                ),
              ],
              <SchedJob>[
                _job(
                  'Q',
                  pending: _units(3, 10000),
                  localAllowed: false,
                  remoteAllowed: true,
                  quick: quick,
                ),
              ],
              running: <SchedRunning>[_run('t', 'X', 'warm', 0, estMs: 60000)],
            ),
            extras: SchedWorldExtras(
              jobCommit: const <String, String>{'Q': 'c'},
              quickLeftElsewhereMs: leftMs,
            ),
          );
      expect(tests(quick: true), isEmpty);
      expect(_nodesOf(tests(quick: false)), <String>{'cold'});
      expect(_nodesOf(tests(quick: true, leftMs: 0)), <String>{
        'cold',
      }, reason: 'the next slot need not be its own');
    });
  });

  group('priority: the merge gate before everyone (SchedPriority)', () {
    const SchedPriority gate = SchedPriority.gate;

    test('a gate job takes a freed slot before an ordinary one, though it '
        'has more running and came later', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(slots: 3)],
          <SchedJob>[
            _job('N', pending: _units(5, 10000)),
            _job(
              'G',
              submittedUs: 100,
              pending: _units(50, 10000, from: 100),
              running: 2,
              priority: gate,
            ),
          ],
          running: <SchedRunning>[
            _run('g0', 'G', kSchedLocalNode, 0, estMs: 60000),
            _run('g1', 'G', kSchedLocalNode, 1, estMs: 60000),
          ],
        ),
      );
      expect(ps.single.job, 'G');
    });

    test('every free slot goes to the gate while it has work; ordinary '
        'jobs get what it cannot use', () {
      // Builds: one unit per batch, so the two gate units take two slots.
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(slots: 3)],
          <SchedJob>[
            _job('N', kind: SchedJobKind.build, pending: _units(5, 10000)),
            _job(
              'G',
              kind: SchedJobKind.build,
              submittedUs: 100,
              pending: _units(2, 10000, from: 100),
              priority: gate,
            ),
          ],
        ),
      );
      expect(
        <String>[for (final SchedPlacement p in ps) p.job],
        <String>['G', 'G', 'N'],
      );
    });

    test('gate against gate: fairness within the class, nobody starves', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(slots: 4)],
          <SchedJob>[
            _job('G1', pending: _units(100, 10000), priority: gate),
            _job(
              'G2',
              submittedUs: 100,
              pending: _units(100, 10000, from: 500),
              priority: gate,
            ),
            _job('N', submittedUs: 1, pending: _units(1, 10000, from: 900)),
          ],
        ),
      );
      expect(ps.where((SchedPlacement p) => p.job == 'G1').length, 2);
      expect(ps.where((SchedPlacement p) => p.job == 'G2').length, 2);
    });

    List<SchedPlacement> memory(SchedPriority priority) => schedPlace(
      _world(
        <SchedNode>[_local(memBudgetMb: 10000)],
        <SchedJob>[
          _job(
            'R',
            pending: _units(10, 10000),
            memMb: 6000,
            priority: priority,
          ),
          _job(
            'S',
            submittedUs: 10,
            pending: <SchedUnit>[_u(1, 1000)],
            memMb: 3000,
          ),
        ],
        running: <SchedRunning>[
          _run('x', 'X', kSchedLocalNode, 0, memMb: 6000, estMs: 600000),
        ],
      ),
    );

    test('a gate job blocked by this machine\'s memory reserves at once, '
        'without the kSchedReserveAfter clock', () {
      expect(memory(SchedPriority.normal).single.job, 'S');
      expect(memory(gate), isEmpty);
    });

    test('an ordinary job\'s reservation never holds memory against the '
        'gate', () {
      final SchedWorld world = _world(
        <SchedNode>[_local(memBudgetMb: 10000)],
        <SchedJob>[
          _job(
            'R',
            pending: _units(10, 10000),
            memMb: 8000,
            blockedSinceUs: _now - 10 * 60 * _sec,
          ),
          _job(
            'G',
            submittedUs: 10,
            pending: <SchedUnit>[_u(1, 1000)],
            memMb: 4000,
            priority: gate,
          ),
        ],
        running: <SchedRunning>[
          _run('x', 'X', kSchedLocalNode, 0, memMb: 3000, estMs: 600000),
        ],
      );
      expect(schedPlace(world).single.job, 'G');
    });

    test('gate against gate: the earlier gate\'s reservation holds against '
        'a later one', () {
      final SchedWorld world = _world(
        <SchedNode>[_local(memBudgetMb: 10000)],
        <SchedJob>[
          _job('G1', pending: _units(10, 10000), memMb: 6000, priority: gate),
          _job(
            'G2',
            submittedUs: 10,
            pending: <SchedUnit>[_u(100, 1000)],
            memMb: 3000,
            priority: gate,
          ),
        ],
        running: <SchedRunning>[
          _run('x', 'X', kSchedLocalNode, 0, memMb: 6000, estMs: 600000),
        ],
      );
      expect(schedPlace(world), isEmpty);
      final SchedNodeWait w = schedWaits(world, 'G2').single;
      expect(w.kind, SchedWaitKind.memory);
      expect(w.why, contains('6000 MB held for a job ahead of it'));
    });

    test('schedEta counts the gate ahead of an ordinary job', () {
      final SchedWorld world = _world(
        <SchedNode>[_local(slots: 1)],
        <SchedJob>[
          _job('N', pending: <SchedUnit>[_u(1, 60000)]),
          _job(
            'G',
            submittedUs: 100,
            pending: <SchedUnit>[_u(2, 60000)],
            priority: gate,
          ),
        ],
      );
      expect(schedEta(world, 'G'), isNull, reason: 'starts now');
      expect(schedEta(world, 'N'), const Duration(seconds: 60));
    });
  });

  group('batches of a node with an overhead (BUG-6447)', () {
    const SchedWorldExtras warm = SchedWorldExtras(
      jobCommit: <String, String>{'J': 'c'},
    );
    const Map<int, String> ready = <int, String>{0: 'c'};
    SchedNode node(int i, {int? overheadMs, int? loadMs, double speed = 1}) =>
        _remote(
          'cloud-$i',
          slots: 1,
          warm: ready,
          speed: speed,
          overheadMs: overheadMs,
          loadMs: loadMs,
        );

    int weight(SchedWorld w) => schedPlace(w, extras: warm).first.units.fold(
      0,
      (int s, int id) => s + w.jobs.first.pending[id].weightMs,
    );

    test('a batch is long enough to be worth its overhead', () {
      SchedWorld world(int? overheadMs) => _world(
        <SchedNode>[
          for (int i = 0; i < 8; i++) node(i, overheadMs: overheadMs),
        ],
        <SchedJob>[
          _job(
            'J',
            remoteAllowed: true,
            localAllowed: false,
            pending: _units(400, 1000, from: 0),
            running: 7,
          ),
        ],
        running: <SchedRunning>[
          for (int i = 1; i < 8; i++)
            _run('t$i', 'J', 'cloud-$i', 0, estMs: 200000),
        ],
      );
      expect(weight(world(null)), 25000);
      expect(weight(world(3000)), 25000, reason: 'an ssh node: as before');
      expect(weight(world(27000)), 108000);
      expect(weight(world(600000)), 120000, reason: 'bounded');
    });

    test('a small run is not spread over every free machine, each compiling '
        'the app for a few files (2027-01-01: 196 batches of one file)', () {
      ({int batches, int machineS, int doneS}) place(int files, {int? load}) {
        const int startMs = 20000 + 48000;
        final List<SchedPlacement> placed = schedPlace(
          _world(
            <SchedNode>[
              for (int i = 0; i < 16; i++)
                node(i, overheadMs: 20000, loadMs: load),
            ],
            <SchedJob>[
              _job(
                'J',
                remoteAllowed: true,
                localAllowed: false,
                pending: _units(files, 2000, from: 0),
              ),
            ],
          ),
          extras: warm,
        );
        final List<int> ms = <int>[
          for (final SchedPlacement p in placed)
            startMs + 2000 * p.units.length,
        ];
        expect(
          placed.fold(0, (int n, SchedPlacement p) => n + p.units.length),
          files,
        );
        return (
          batches: placed.length,
          machineS: ms.fold(0, (int a, int b) => a + b) ~/ 1000,
          doneS: ms.reduce((int a, int b) => a > b ? a : b) ~/ 1000,
        );
      }

      for (final int files in <int>[40, 85]) {
        final before = place(files);
        final after = place(files, load: 48000);
        printOnFailure('$files files: before $before, after $after');
        expect(after.batches, lessThanOrEqualTo(files * 2 ~/ 60 + 1));
        expect(after.machineS, lessThan(before.machineS * 0.8));
        expect(
          after.doneS,
          lessThan(before.doneS + 68),
          reason: 'at most one start later',
        );
      }
    });

    test('memory still says how many: the floor goes under it', () {
      final SchedWorld w = _world(
        <SchedNode>[node(0, overheadMs: 27000)],
        <SchedJob>[
          _job(
            'J',
            remoteAllowed: true,
            localAllowed: false,
            pending: _units(400, 1000, from: 0),
            memShortUnits: const <String, int>{'cloud-0': 3},
          ),
        ],
      );
      expect(schedPlace(w, extras: warm).single.units, hasLength(3));
    });

    /// Runs [weights] on eight nodes, one of them [slow] times slower, each
    /// batch taking 27 s besides its tests.
    ({int batches, double doneS}) simulate(int? overheadMs, {double slow = 1}) {
      final List<SchedNode> nodes = <SchedNode>[
        for (int i = 0; i < 8; i++)
          node(i, overheadMs: overheadMs, speed: i == 0 ? slow : 1),
      ];
      List<SchedUnit> pending = <SchedUnit>[
        for (int i = 0; i < 600; i++) _u(i, 1000 + (i * 7919) % 5000),
      ];
      List<SchedRunning> running = <SchedRunning>[];
      int now = _now;
      int batches = 0;
      while (true) {
        final Map<int, SchedUnit> byId = <int, SchedUnit>{
          for (final SchedUnit u in pending) u.id: u,
        };
        for (final SchedPlacement p in schedPlace(
          SchedWorld(
            nowUs: now,
            nodes: nodes,
            jobs: <SchedJob>[
              _job(
                'J',
                remoteAllowed: true,
                localAllowed: false,
                pending: pending,
                running: running.length,
              ),
            ],
            running: running,
          ),
          extras: warm,
        )) {
          batches++;
          final int ms = p.units.fold(
            0,
            (int s, int u) => s + byId[u]!.weightMs,
          );
          running.add(
            _run(
              't$batches',
              'J',
              p.node,
              0,
              startedUs: now,
              estMs:
                  27000 +
                  (ms *
                          nodes
                              .firstWhere((SchedNode n) => n.name == p.node)
                              .speed)
                      .round(),
            ),
          );
          pending = <SchedUnit>[
            for (final SchedUnit u in pending)
              if (!p.units.contains(u.id)) u,
          ];
        }
        if (running.isEmpty) break;
        int end(SchedRunning r) => r.startedUs + r.estMs * 1000;
        now = running.map(end).reduce((int a, int b) => a < b ? a : b);
        running = <SchedRunning>[
          for (final SchedRunning r in running)
            if (end(r) > now) r,
        ];
      }
      return (batches: batches, doneS: (now - _now) / _sec);
    }

    for (final double slow in <double>[1, 3]) {
      test('fewer batches and an earlier end, one node $slow x slower', () {
        final before = simulate(null, slow: slow);
        final after = simulate(27000, slow: slow);
        printOnFailure('before $before, after $after');
        expect(after.batches, lessThan(before.batches * 0.75));
        expect(after.doneS, lessThan(before.doneS));
      });
    }
  });

  group('getting ready as measured (BUG-6450)', () {
    const SchedWorldExtras c = SchedWorldExtras(
      jobCommit: <String, String>{'J': 'c'},
    );
    test(
      'from nothing, from another commit, there already, never measured',
      () {
        int ms(Map<int, String> warm, {int? prepareMs, int? freshPrepareMs}) =>
            schedPrepareMs(
              _remote(
                'n',
                warm: warm,
                prepareMs: prepareMs,
                freshPrepareMs: freshPrepareMs,
              ),
              0,
              'c',
            );
        const Map<int, String> other = <int, String>{0: 'b'};
        expect(ms(<int, String>{}, prepareMs: 9, freshPrepareMs: 600), 600);
        expect(ms(other, prepareMs: 9, freshPrepareMs: 600), 9);
        expect(ms(<int, String>{0: 'c'}, prepareMs: 9), 0);
        expect(ms(<int, String>{}, prepareMs: 9), 9);
        expect(ms(other, freshPrepareMs: 600), kSchedColdPrepareMs);
      },
    );

    SchedWorld world({
      required int tests,
      required int coldMs,
      bool runs = true,
      Set<DistPlatform>? only,
    }) => _world(
      <SchedNode>[
        _remote(
          'warm',
          slots: 1,
          platform: DistPlatform.macos,
          warm: const <int, String>{0: 'c'},
        ),
        _remote(
          'cold',
          slots: 1,
          freshPrepareMs: coldMs,
          platform: DistPlatform.linux,
        ),
      ],
      <SchedJob>[
        _job(
          'J',
          remoteAllowed: true,
          localAllowed: false,
          pending: _units(tests, 1000, from: 0, platforms: only),
          running: runs ? 1 : 0,
        ),
      ],
      running: <SchedRunning>[
        _run('t', runs ? 'J' : 'X', 'warm', 0, estMs: 60000),
      ],
    );

    test('a slot ready only after the others are done gets nothing', () {
      List<String> on(SchedWorld w) => <String>[
        for (final SchedPlacement p in schedPlace(w, extras: c)) p.node,
      ];
      // Done by `warm` after 60 + 100 s.
      expect(on(world(tests: 100, coldMs: 600000)), isEmpty);
      expect(on(world(tests: 100, coldMs: 30000)), <String>['cold']);
      expect(on(world(tests: 900, coldMs: 600000)), <String>['cold']);
      expect(on(world(tests: 100, coldMs: 600000, runs: false)), <String>[
        'cold',
      ], reason: 'nothing of the job runs: nobody is sure to do it');
      expect(
        on(
          world(
            tests: 100,
            coldMs: 600000,
            only: const <DistPlatform>{DistPlatform.linux},
          ),
        ),
        <String>['cold'],
        reason: 'the other cannot run them',
      );
    });
  });

  group('asking for one more cloud machine (BUG-6451)', () {
    // How many of sixteen are asked for with [there] at work already.
    int asked(
      int workMin, {
      int there = 0,
      int freshS = 300,
      double speed = 1,
    }) {
      final SchedWorld w = _world(
        <SchedNode>[
          for (int i = 1; i <= 16; i++)
            _remote(
              'cloud-$i',
              slots: 1,
              speed: speed,
              cloud: true,
              platform: DistPlatform.linux,
              healthy: i <= there,
              warm: i <= there
                  ? const <int, String>{0: 'c'}
                  : const <int, String>{},
              freshPrepareMs: freshS * 1000,
            ),
        ],
        <SchedJob>[
          _job(
            'J',
            remoteAllowed: true,
            localAllowed: false,
            cloudOk: true,
            pending: _units(workMin * 6, 10000, from: 0),
          ),
        ],
      );
      final Map<String, int> arriving = <String, int>{};
      for (final SchedNode n in w.nodes) {
        if (n.healthy) continue;
        if (schedWorthAsking(
          schedExpecting(w, arriving),
          n,
          startMs: 210000,
          extras: const SchedWorldExtras(jobCommit: <String, String>{'J': 'c'}),
        )) {
          arriving[n.name] = 210000;
        }
      }
      return arriving.length;
    }

    test('the reserve is first for each unit with no usable primary '
        '(BUG-6880)', () {
      final SchedNode reserve = _remote(
        'codex-1',
        slots: 1,
        cloud: true,
        healthy: false,
        reserveWhy: 'in reserve',
        capabilities: const <String>{'cargo'},
      );
      SchedJob job({
        Set<String>? nodes,
        Map<String, Set<int>> avoid = const <String, Set<int>>{},
        Map<String, String> short = const <String, String>{},
        bool needsCargo = false,
      }) => _job(
        'j',
        remoteAllowed: true,
        localAllowed: false,
        nodes: nodes,
        prepareKey: 'key',
        avoid: avoid,
        memShortWhy: short,
        cloudProviders: SchedCloudProvider.values.toSet(),
        pending: <SchedUnit>[
          _u(1, 1000, capabilities: <String>{if (needsCargo) 'cargo'}),
          _u(2, 2000),
        ],
      );
      int demand(SchedJob j, SchedNode primary, {bool coming = false}) {
        final SchedWorld w = _world(
          <SchedNode>[primary, reserve],
          <SchedJob>[j],
        );
        final Duration waiting = schedWaitingFor(
          reserve,
          w.jobs,
          nodes: w.nodes,
        );
        final Map<String, int> arrivals = <String, int>{
          if (coming) primary.name: 100000,
        };
        expect(
          schedWorthAsking(
            schedExpecting(w, arrivals),
            reserve,
            startMs: 210000,
          ),
          waiting > Duration.zero,
        );
        expect(
          schedFallsShort(
            schedExpecting(w, arrivals),
            reserve,
            startMs: 210000,
          ),
          isFalse,
        );
        return waiting.inMilliseconds;
      }

      final SchedNode up = _remote('cloud-1', cloud: true);
      expect(demand(job(), up), 0);
      expect(demand(job(needsCargo: true), up), 1000);
      expect(
        demand(
          job(
            avoid: <String, Set<int>>{
              'cloud-1': <int>{1},
            },
          ),
          up,
        ),
        1000,
        reason: 'another unit can still use Claude',
      );
      expect(demand(job(nodes: <String>{'cloud-2', 'codex-1'}), up), 3000);
      expect(demand(job(nodes: <String>{'cloud-1'}), up), 0);
      expect(
        demand(job(short: <String, String>{'cloud-1': 'no room'}), up),
        3000,
      );
      expect(
        demand(
          job(),
          _remote('cloud-1', cloud: true, cannotPrepare: const <String>{'key'}),
        ),
        3000,
      );
      expect(
        demand(
          job(),
          _remote('cloud-1', cloud: true, slots: 1, busySlots: const <int>{0}),
        ),
        3000,
      );
      expect(
        demand(
          job(),
          _remote('cloud-1', cloud: true, healthy: false, askable: false),
        ),
        3000,
      );
      expect(
        demand(
          job(),
          _remote('cloud-1', cloud: true, healthy: false, askable: true),
        ),
        0,
      );
      expect(
        demand(
          job(needsCargo: true),
          _remote('cloud-1', cloud: true, healthy: false, coming: true),
          coming: true,
        ),
        1000,
      );
      expect(
        demand(
          job(),
          _remote(
            'cloud-1',
            cloud: true,
            healthy: false,
            coming: true,
            cannotPrepare: const <String>{'key'},
          ),
          coming: true,
        ),
        3000,
      );
    });

    test('an unusable arriving machine is neither the first for this unit '
        'nor capacity for a further ask (BUG-6880)', () {
      final SchedNode next = _remote(
        'cloud-3',
        cloud: true,
        slots: 1,
        healthy: false,
        freshPrepareMs: 300000,
      );
      bool ask(int minutes, {bool blocked = false}) {
        final SchedWorld w = _world(
          <SchedNode>[
            _remote(
              'cloud-1',
              slots: 1,
              cloud: true,
              healthy: false,
              freshPrepareMs: 300000,
              cannotPrepare: <String>{if (blocked) 'k'},
            ),
            if (minutes > 1)
              _remote(
                'cloud-2',
                slots: 1,
                cloud: true,
                warm: const <int, String>{0: 'c'},
              ),
            next,
          ],
          <SchedJob>[
            _job(
              'j',
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              prepareKey: 'k',
              pending: _units(minutes, 60000),
            ),
          ],
        );
        return schedWorthAsking(
          schedExpecting(w, const <String, int>{'cloud-1': 210000}),
          next,
          startMs: 210000,
          extras: const SchedWorldExtras(jobCommit: <String, String>{'j': 'c'}),
        );
      }

      expect(ask(1), isFalse);
      expect(ask(1, blocked: true), isTrue);
      expect(ask(30), isFalse);
      expect(ask(30, blocked: true), isTrue);
    });

    test(
      'one unrestricted test cannot contribute every slot to a restricted suite',
      () {
        final SchedNode spare = _remote(
          'codex-1',
          cloud: true,
          slots: 1,
          healthy: false,
          freshPrepareMs: 300000,
          capabilities: const <String>{'cargo', 'node'},
          reserveWhy: 'standby',
        );
        bool short(
          int minutes, {
          bool both = false,
          bool avoid = false,
          bool mixed = true,
        }) {
          final SchedWorld w = _world(
            <SchedNode>[
              for (int n = 1; n <= 2; n++)
                _remote(
                  'cloud-$n',
                  cloud: true,
                  slots: 1,
                  capabilities: <String>{'node', if (n == 2 || both) 'cargo'},
                  warm: const <int, String>{0: 'same'},
                ),
              spare,
            ],
            <SchedJob>[
              _job(
                'J',
                localAllowed: false,
                remoteAllowed: true,
                cloudProviders: SchedCloudProvider.values.toSet(),
                avoid: <String, Set<int>>{
                  if (avoid)
                    'cloud-1': <int>{for (int i = 0; i < minutes; i++) i},
                },
                pending: <SchedUnit>[
                  for (int i = 0; i < minutes; i++)
                    _u(i, 60000, capabilities: const <String>{'cargo'}),
                  if (mixed) _u(minutes, 1000),
                ],
              ),
            ],
          );
          const SchedWorldExtras extras = SchedWorldExtras(
            jobCommit: <String, String>{'J': 'same'},
          );
          final SchedWorld demand = schedCloudDemand(w, extras: extras);
          expect(schedCloudDemand(demand, extras: extras), same(demand));
          return schedFallsShort(
            demand,
            spare,
            startMs: 210000,
            extras: extras,
          );
        }

        // The two slots able to run cargo provide 1020 + 510 seconds.
        expect(short(25), isFalse);
        expect(short(30, mixed: false), isTrue);
        expect(short(30), isTrue);
        expect(short(30, both: true), isFalse);
        expect(short(30, both: true, avoid: true), isTrue);
      },
    );

    test(
      'assignments can be rearranged when two eligibility classes overlap',
      () {
        final SchedNode spare = _remote(
          'codex-1',
          cloud: true,
          slots: 1,
          healthy: false,
          freshPrepareMs: 300000,
          capabilities: const <String>{'cargo', 'node', 'python'},
          reserveWhy: 'standby',
        );
        final SchedWorld w = _world(
          <SchedNode>[
            _remote(
              'cloud-1',
              cloud: true,
              slots: 1,
              capabilities: const <String>{'node', 'python'},
              warm: const <int, String>{0: 'c'},
            ),
            _remote(
              'cloud-2',
              cloud: true,
              slots: 1,
              capabilities: const <String>{'cargo', 'node'},
              warm: const <int, String>{0: 'c'},
            ),
            _remote(
              'cloud-3',
              cloud: true,
              slots: 1,
              capabilities: const <String>{'cargo', 'python'},
              warm: const <int, String>{0: 'c'},
            ),
            spare,
          ],
          <SchedJob>[
            _job(
              'j',
              localAllowed: false,
              remoteAllowed: true,
              cloudProviders: SchedCloudProvider.values.toSet(),
              pending: <SchedUnit>[
                _u(1, 1020000, capabilities: const <String>{'node'}),
                _u(2, 1020000, capabilities: const <String>{'cargo'}),
                _u(3, 1530000, capabilities: const <String>{'python'}),
              ],
            ),
          ],
        );
        expect(
          schedFallsShort(
            w,
            spare,
            startMs: 210000,
            extras: const SchedWorldExtras(
              jobCommit: <String, String>{'j': 'c'},
            ),
          ),
          isFalse,
        );
      },
    );

    test('each works longer than it takes to be of use', () {
      expect(asked(1), 1, reason: 'the first comes with anything');
      expect(asked(16), 1);
      // S = 8.5 min: n machines work W / n each, more than S.
      expect(asked(60), 7);
      expect(asked(120), 14);
      expect(asked(400), 16);
    });

    test('Claude\'s are too few when all of them busy it would be worth one '
        'more; what Codex does of it does not count', () {
      // [busy] of Claude's at work for five minutes more, [idle] idle.
      bool short(
        int workMin, {
        required int busy,
        int idle = 0,
        int codex = 0,
        Set<SchedCloudProvider>? may,
      }) {
        final SchedNode away = _remote(
          'codex-16',
          slots: 1,
          cloud: true,
          healthy: false,
          reserveWhy: 'in reserve',
          freshPrepareMs: 300000,
        );
        final SchedWorld w = _world(
          <SchedNode>[
            for (int i = 1; i <= busy + idle; i++)
              _remote(
                'cloud-$i',
                slots: 1,
                cloud: true,
                warm: const <int, String>{0: 'c'},
              ),
            for (int i = 1; i <= codex; i++)
              _remote(
                'codex-$i',
                slots: 1,
                cloud: true,
                warm: const <int, String>{0: 'c'},
              ),
            away,
          ],
          <SchedJob>[
            _job(
              'J',
              remoteAllowed: true,
              localAllowed: false,
              cloudOk: true,
              cloudProviders: may ?? SchedCloudProvider.values.toSet(),
              pending: _units(workMin * 6, 10000, from: 0),
            ),
          ],
          running: <SchedRunning>[
            for (int i = 1; i <= busy; i++)
              _run('t$i', 'J', 'cloud-$i', 0, estMs: 300000),
          ],
        );
        const SchedWorldExtras extras = SchedWorldExtras(
          jobCommit: <String, String>{'J': 'c'},
        );
        expect(
          schedWorthAsking(w, away, startMs: 210000, extras: extras),
          may == null ? isFalse : anything,
          reason: 'in reserve',
        );
        return schedFallsShort(w, away, startMs: 210000, extras: extras);
      }

      // S = 8.5 min: T > 17 min.
      expect(short(100, busy: 16), isFalse, reason: '5 + 100 / 16');
      expect(short(300, busy: 16), isTrue, reason: '5 + 300 / 16');
      expect(short(200, busy: 16, idle: 0), isFalse);
      expect(short(300, busy: 0, idle: 20), isFalse, reason: 'idle ones');
      expect(short(300, busy: 16, codex: 15), isTrue);
      expect(
        short(
          300,
          busy: 16,
          may: <SchedCloudProvider>{SchedCloudProvider.codex},
        ),
        isFalse,
        reason: 'not work that Claude\'s may do',
      );
    });

    test(
      'one to be spared is not asked for a little work, the first neither',
      () {
        bool worth(int units, {required bool sparing}) => schedWorthAsking(
          _world(
            <SchedNode>[
              _remote('cloud-1', slots: 1, cloud: true, healthy: false),
            ],
            <SchedJob>[
              _job(
                'J',
                remoteAllowed: true,
                localAllowed: false,
                cloudOk: true,
                pending: _units(units, 10000),
              ),
            ],
          ),
          SchedNode(
            name: 'cloud-1',
            platform: DistPlatform.linux,
            slots: 1,
            capabilities: const <String>{},
            cloud: true,
            healthy: false,
            sparing: sparing,
          ),
          startMs: 210000,
        );
        expect(
          (worth(6, sparing: false), worth(6, sparing: true)),
          (true, false),
        );
        // Alone it takes the work and its own start, more than twice that.
        expect(worth(600, sparing: true), isTrue);
      },
    );

    test('a reserve is not asked for a little work beside those it stands in '
        'for', () {
      bool worth({required bool claudeUp}) => schedWorthAsking(
        _world(
          <SchedNode>[
            _remote('cloud-1', slots: 1, cloud: true, healthy: claudeUp),
            _remote('codex-1', slots: 1, cloud: true, healthy: false),
          ],
          <SchedJob>[
            _job(
              'J',
              remoteAllowed: true,
              localAllowed: false,
              cloudOk: true,
              cloudProviders: SchedCloudProvider.values.toSet(),
              pending: _units(6, 10000),
            ),
          ],
        ),
        _remote('codex-1', slots: 1, cloud: true, healthy: false),
        startMs: 210000,
      );
      expect((worth(claudeUp: false), worth(claudeUp: true)), (true, false));
    });

    test('Claude\'s first, even where Codex\'s would be faster', () {
      final List<SchedPlacement> placed = schedPlace(
        _world(
          <SchedNode>[
            for (final (String name, double speed) in <(String, double)>[
              ('codex-1', 0.5),
              ('cloud-1', 1),
            ])
              _remote(name, slots: 1, cloud: true, speed: speed),
          ],
          <SchedJob>[
            _job(
              'J',
              remoteAllowed: true,
              localAllowed: false,
              cloudOk: true,
              cloudProviders: SchedCloudProvider.values.toSet(),
              pending: _units(1, 10000),
            ),
          ],
        ),
      );
      expect(_nodesOf(placed), <String>{'cloud-1'});
    });

    group('what else could do the work (BUG-6502):', () {
      // Two halves of a gate from one worktree, [suites] each, beside the
      // machines of 2026-12-25 (their memory takes one batch of the app at a
      // time, whatever their slots) and the one cloud machine up.
      int gate(
        int suites, {
        required double local,
        required double mac,
        int macMb = 11200,
        bool macRuns = false,
      }) {
        final SchedWorld w = _world(
          <SchedNode>[
            _local(speed: local),
            _remote(
              'mac',
              speed: mac,
              platform: DistPlatform.macos,
              memBudgetMb: macMb,
              measuredMb: const <String, int>{'test': 9500},
            ),
            _remote(
              'linux',
              speed: 0.76,
              memBudgetMb: 16200,
              measuredMb: const <String, int>{'test': 9500},
            ),
            _remote('mac2', speed: 0.81, slots: 1),
            for (int i = 1; i <= 16; i++)
              _remote(
                'cloud-$i',
                slots: 1,
                speed: 1.27,
                cloud: true,
                healthy: i == 1,
                freshPrepareMs: 90000,
                overheadMs: 27000,
              ),
          ],
          <SchedJob>[
            for (int i = 1; i <= 2; i++)
              _job(
                'J$i',
                remoteAllowed: true,
                cloudOk: true,
                worktreeExclusive: 'C:/wt',
                pending: _units(suites, 2947),
              ),
          ],
          running: <SchedRunning>[
            // Something small of others on both slots, nearly over.
            if (macRuns)
              for (int i = 0; i < 2; i++)
                _run('r$i', 'other', 'mac', i, estMs: 1000),
          ],
        );
        final Map<String, int> arriving = <String, int>{};
        for (final SchedNode n in w.nodes) {
          if (!n.cloud || n.healthy) continue;
          if (schedWorthAsking(
            schedExpecting(w, arriving),
            n,
            startMs: 210000,
          )) {
            arriving[n.name] = 210000;
          }
        }
        return arriving.length;
      }

      test('a machine that 16 small suites made look 25 times as fast keeps '
          'every cloud machine away; its real speed does not', () {
        expect(gate(798, local: 2.43, mac: 0.04), 0);
        expect(gate(798, local: 1.3, mac: 0.83), 7);
        expect(gate(200, local: 1.3, mac: 0.83), 0, reason: 'a few minutes');
      });

      test('a slot whose batch does not fit beside the other is none', () {
        expect(gate(798, local: 1.3, mac: 0.83, macMb: 20000), 4);
        expect(gate(798, local: 1.3, mac: 0.83, macRuns: true), 7);
        expect(
          gate(798, local: 1.3, mac: 0.83, macMb: 20000, macRuns: true),
          4,
        );
      });

      test('jobs of one worktree have one slot here, not three', () {
        // Nothing but this machine and the clouds.
        int here(
          String Function(int i) worktree, {
          int? runsMs,
          int foreign = 0,
        }) {
          final SchedWorld w = _world(
            <SchedNode>[
              _local(foreignSlots: foreign),
              for (int i = 1; i <= 16; i++)
                _remote(
                  'cloud-$i',
                  slots: 1,
                  cloud: true,
                  healthy: i == 1,
                  freshPrepareMs: 90000,
                ),
            ],
            <SchedJob>[
              // Short enough each for this machine to take some.
              for (int i = 1; i <= 120; i++)
                _job(
                  'J$i',
                  remoteAllowed: true,
                  cloudOk: true,
                  worktreeExclusive: worktree(i),
                  pending: _units(2, 10000),
                ),
            ],
            running: <SchedRunning>[
              if (runsMs != null)
                _run(
                  'r',
                  'J1',
                  kSchedLocalNode,
                  0,
                  estMs: runsMs,
                  worktreeExclusive: worktree(1),
                ),
            ],
          );
          final Map<String, int> arriving = <String, int>{};
          for (final SchedNode n in w.nodes) {
            if (!n.cloud || n.healthy) continue;
            if (schedWorthAsking(
              schedExpecting(w, arriving),
              n,
              startMs: 210000,
            )) {
              arriving[n.name] = 210000;
            }
          }
          return arriving.length;
        }

        final int apart = here((int i) => 'C:/wt$i');
        final int one = here((_) => 'C:/wt');
        expect(
          (apart, one, here((_) => 'C:/wt', runsMs: 1200000)),
          (0, 4, 6),
          reason:
              'two slots less; and the one only once what runs there is over',
        );
        expect(
          <int>[
            for (int held = 0; held <= 3; held++)
              here((int i) => 'C:/wt$i', foreign: held),
          ],
          <int>[apart, 2, one, 6],
          reason: 'nor those that somebody outside the scheduler holds',
        );
      });
    });

    group('beside an overloaded machine (BUG-6921):', () {
      // 2026-12-30, 13:03: four jobs of one worktree, 66 suites, behind a batch
      // that had run for 497 s, on the one slot of a coding session's machine.
      int asks({
        required double local,
        double cloud = 1,
        List<int> jobsMs = const <int>[326000, 214000, 270000, 320000],
      }) {
        final SchedWorld w = _world(
          <SchedNode>[
            _local(slots: 1, memBudgetMb: 12288, speed: local),
            for (int i = 1; i <= 4; i++)
              _remote(
                'cloud-$i',
                slots: 1,
                cloud: true,
                healthy: false,
                sparing: true,
                speed: cloud,
              ),
          ],
          <SchedJob>[
            for (final (int i, int ms) in jobsMs.indexed)
              _job(
                'J$i',
                remoteAllowed: true,
                cloudOk: true,
                memMb: 7680,
                localCopies: '/wt/integ',
                pending: _units(10, ms ~/ 10),
              ),
          ],
          running: <SchedRunning>[
            _run(
              't3',
              'other',
              kSchedLocalNode,
              0,
              startedUs: _now - 497 * _sec,
              estMs: 7000,
              worktreeExclusive: '/wt/integ',
            ),
          ],
        );
        final Map<String, int> arriving = <String, int>{};
        for (final SchedNode n in w.nodes) {
          if (n.cloud &&
              schedWorthAsking(
                schedExpecting(w, arriving),
                n,
                startMs: 360000,
              )) {
            arriving[n.name] = 360000;
          }
        }
        return arriving.length;
      }

      test('one is asked for that is soon done with what would take this '
          'machine an hour and more', () {
        // 1130 s of work: over three hours here at 497 s for 45.3 s, 40 min
        // with one that takes 21 min to be ready.
        expect(asks(local: 497 / 45.3), 1);
        expect(asks(local: 4), 1);
        expect(asks(local: 1), 0, reason: 'done here before it is ready');
        expect(
          asks(local: 497 / 45.3, jobsMs: const <int>[60000]),
          0,
          reason: 'saves less than its start',
        );
      });

      test('beside one as fast as it, as ever: 2S for all of it, and one that '
          'is slower itself needs no more', () {
        // 42 min less the 497 s this is still busy, and 21 min of its own. Once
        // one is on its way this machine leaves the tests to it: one more then
        // takes half of them all.
        expect(asks(local: 1, jobsMs: const <int>[3200000]), 0);
        expect(asks(local: 1, jobsMs: const <int>[3400000]), 2);
        expect(asks(local: 1, cloud: 3, jobsMs: const <int>[2400000]), 0);
        expect(asks(local: 1, cloud: 3, jobsMs: const <int>[2600000]), 4);
      });
    });

    // 2026-12-31, 11:48 UTC, the shared scheduler of a coding session as
    // `heavy.dart --status` had it: 13 jobs in the queue, five machines that had
    // not paused between two batches for half an hour, one of them (cloud-3)
    // with work of the scheduler before this one; cloud-1 gone silent, cloud-5
    // asked for and never come, the ten others never asked for (BUG-7008).
    group('a queue that does not get shorter:', () {
      SchedWorld queue({required bool now, int jobs = 12}) => _world(
        <SchedNode>[
          _local(slots: 1, memBudgetMb: 12288, speed: 3.46, attended: false),
          for (int i = 1; i <= 16; i++)
            _remote(
              'cloud-$i',
              slots: 1,
              cloud: true,
              healthy: const <int>{2, 3, 4, 6}.contains(i),
              busySlots: i == 3 ? const <int>{0} : const <int>{},
              memBudgetMb: 14336,
              speed: switch (i) {
                2 => 2.42,
                4 => 9.13,
                _ => 8.77,
              },
              overheadMs: 20000,
              prepareMs: 48000,
              freshPrepareMs: 130000,
              loadMs: 25000,
            ),
        ],
        <SchedJob>[
          for (final (int i, (int minutes, int suites)) in <(int, int)>[
            (12, 5), (11, 2), (6, 3), (4, 11), (3, 1), (3, 1), //
            // The parts of an analyze.
            (7, 0), (7, 0), (6, 0), (6, 0), (6, 0), (6, 0),
          ].take(jobs).indexed)
            _job(
              'J$i',
              kind: suites == 0 ? SchedJobKind.analyze : SchedJobKind.test,
              submittedUs: _now - (now ? 0 : minutes * 60 * _sec),
              quick: true,
              remoteAllowed: true,
              cloudOk: true,
              memMb: suites == 0 ? 12288 : 6912,
              pending: suites == 0
                  ? _units(1, 60000, from: 100 * i)
                  : _units(suites, 12000, from: 100 * i),
            ),
        ],
        running: <SchedRunning>[
          for (final (String node, int ran, int est) in <(String, int, int)>[
            (kSchedLocalNode, 84, 120),
            ('cloud-2', 61, 200),
            ('cloud-4', 12, 80),
            ('cloud-6', 108, 180),
          ])
            _run(
              't-$node',
              'other',
              node,
              0,
              memMb: 6912,
              startedUs: _now - ran * _sec,
              estMs: est * 1000,
            ),
        ],
      );

      int asks(SchedWorld w) {
        final Map<String, int> arriving = <String, int>{};
        for (final SchedNode n in w.nodes) {
          // The two that did not come are asked again on their own terms.
          if (!n.cloud ||
              n.healthy ||
              const <String>{'cloud-1', 'cloud-5'}.contains(n.name)) {
            continue;
          }
          if (schedWorthAsking(
            schedExpecting(w, arriving),
            n,
            startMs: 274000,
          )) {
            arriving[n.name] = 274000;
          }
        }
        return arriving.length;
      }

      test('what waits is late from when it came, not from each look on', () {
        expect(asks(queue(now: true)), lessThanOrEqualTo(2));
        expect(asks(queue(now: false)), greaterThanOrEqualTo(8));
      });

      test('few of them that waited as long are no reason', () {
        expect(asks(queue(now: false, jobs: 2)), 0);
        expect(asks(queue(now: false, jobs: 6)), lessThanOrEqualTo(2));
      });
    });

    // 2026-12-31, 10:24 to 10:28 UTC: a coding session with 16 machines to ask
    // for and none up; the one slot of its own machine was taken, eight jobs
    // came, and none was asked for in all that time.
    group('the first cloud machine of a coding session:', () {
      SchedWorld session(
        List<(int suites, int ms)> jobs, {
        bool attended = false,
        bool busy = true,
        bool sparing = false,
        Duration? waitLeft = const Duration(minutes: 10),
      }) => _world(
        <SchedNode>[
          _local(slots: 1, memBudgetMb: 12288, attended: attended),
          for (int i = 1; i <= 16; i++)
            _remote(
              'cloud-$i',
              slots: 1,
              cloud: true,
              healthy: false,
              sparing: sparing,
            ),
        ],
        <SchedJob>[
          for (final (int i, (int suites, int ms)) in jobs.indexed)
            _job(
              'J$i',
              remoteAllowed: true,
              cloudOk: true,
              memMb: 7680,
              quick: true,
              waitLeft: waitLeft,
              pending: _units(suites, ms, from: 100 * i),
            ),
        ],
        running: <SchedRunning>[
          if (busy)
            _run(
              't37',
              'other',
              kSchedLocalNode,
              0,
              startedUs: _now - 51 * _sec,
              estMs: 60000,
            ),
        ],
      );
      int asks(SchedWorld w) {
        final Map<String, int> arriving = <String, int>{};
        for (final SchedNode n in w.nodes) {
          if (n.cloud &&
              schedWorthAsking(
                schedExpecting(w, arriving),
                n,
                startMs: 360000,
              )) {
            arriving[n.name] = 360000;
          }
        }
        return arriving.length;
      }

      const List<(int, int)> came = <(int, int)>[
        (20, 6000),
        (7, 3000),
        (30, 6000),
        (4, 3000),
        (6, 3000),
        (27, 6000),
        (12, 14000),
        (8, 6000),
      ];

      test('comes for what waits, also when all of it gives up before it is '
          'there', () {
        expect(asks(session(came)), greaterThanOrEqualTo(1));
        expect(asks(session(came.take(1).toList())), 1);
        expect(asks(session(came, waitLeft: null)), greaterThanOrEqualTo(1));
      });

      test('as before where somebody works on the machine or its use is '
          'spared', () {
        expect(asks(session(came, sparing: true)), 0);
        expect(asks(session(came, sparing: true, attended: true)), 0);
      });

      // The owner's own machine, where the use of one is spared: jobs of a
      // minute or two each, all of which give up after 10 minutes, long before a machine is there.
      test('many small jobs together earn one where a few do not', () {
        SchedWorld small(int n) => session(
          <(int, int)>[for (int i = 0; i < n; i++) (5, 20000)],
          attended: true,
          sparing: true,
        );
        expect(asks(small(4)), 0);
        expect(asks(small(60)), greaterThanOrEqualTo(1));
      });

      test('not for a minute of work a free slot here starts now', () {
        expect(asks(session(<(int, int)>[(4, 5000)], busy: false)), 0);
        expect(asks(session(<(int, int)>[(4, 5000)])), 1);
        expect(asks(session(<(int, int)>[(40, 5000)], busy: false)), 1);
        // One slot, two jobs: the second waits.
        expect(
          asks(session(<(int, int)>[(4, 5000), (4, 5000)], busy: false)),
          1,
        );
      });
    });

    group('what waits and what is asked for go by one prediction (BUG-6921):', () {
      // S: until one asked for now is of use. Nobody was measured yet: 6 min
      // on its way and 15 to get ready; as measured in 2026-12: 3.5 and 4.5.
      const List<({int s, int startMs, int? freshMs, int? overheadMs})> tiers =
          <({int s, int startMs, int? freshMs, int? overheadMs})>[
            (s: 21, startMs: 360000, freshMs: null, overheadMs: null),
            (s: 8, startMs: 210000, freshMs: 273000, overheadMs: 27000),
          ];
      SchedWorld world(
        ({int s, int startMs, int? freshMs, int? overheadMs}) tier,
        List<int> jobsMs, {
        double local = 1,
        int? loadMs,
        int? ranS = 497,
        List<int?> leftS = const <int?>[],
        int clouds = 6,
        int up = 0,
      }) => _world(
        <SchedNode>[
          SchedNode(
            name: kSchedLocalNode,
            platform: DistPlatform.linux,
            capabilities: const <String>{},
            slots: 1,
            memBudgetMb: 12288,
            speed: local,
            loadMs: loadMs,
            flutterVersion: _flutter,
          ),
          for (int i = 1; i <= clouds; i++)
            _remote(
              'cloud-$i',
              slots: 1,
              cloud: true,
              healthy: i <= up,
              // As it is before anybody asked it.
              flutterVersion: i <= up ? _flutter : null,
              sparing: true,
              freshPrepareMs: tier.freshMs,
              overheadMs: tier.overheadMs,
            ),
        ],
        <SchedJob>[
          for (final (int i, int ms) in jobsMs.indexed)
            _job(
              'J$i',
              submittedUs: i,
              remoteAllowed: true,
              cloudOk: true,
              memMb: 7680,
              localCopies: '/wt/integ',
              waitLeft: i < leftS.length && leftS[i] != null
                  ? Duration(seconds: leftS[i]!)
                  : null,
              pending: _units(10, ms ~/ 10),
            ),
        ],
        running: <SchedRunning>[
          if (ranS != null)
            _run(
              't3',
              'other',
              kSchedLocalNode,
              0,
              startedUs: _now - ranS * _sec,
              estMs: 7000,
              worktreeExclusive: '/wt/integ',
            ),
        ],
      );
      // As the daemon asks: one by one, each counting for the next.
      (int, SchedWorld) ask(SchedWorld w, int startMs) {
        final Map<String, int> arriving = <String, int>{};
        SchedWorld now = w;
        final Map<String, Set<String>> foreseen = <String, Set<String>>{};
        for (final SchedNode n in w.nodes) {
          if (!n.cloud || n.healthy) continue;
          if (schedWorthAsking(
            now,
            n,
            startMs: startMs,
            more: <String, int>{
              for (final SchedNode o in w.nodes)
                if (o.cloud && !o.healthy && !arriving.containsKey(o.name))
                  o.name: startMs,
            },
            foreseen: foreseen,
          )) {
            arriving[n.name] = startMs;
            now = schedExpecting(w, arriving);
          }
        }
        return (arriving.length, now);
      }

      test('a wait ends when a machine on its way is there', () {
        final SchedWorld w = _world(
          <SchedNode>[
            _remote(
              'cloud-1',
              cloud: true,
              healthy: false,
              flutterVersion: null,
            ),
          ],
          <SchedJob>[
            _job(
              'J',
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              pending: _units(3, 60000),
            ),
          ],
        );
        expect(schedEta(w, 'J'), isNull);
        expect(
          schedEta(
            schedExpecting(w, const <String, int>{'cloud-1': 210000}),
            'J',
          ),
          const Duration(milliseconds: 210000),
        );
        expect(
          schedPlace(schedExpecting(w, const <String, int>{'cloud-1': 0})),
          isEmpty,
          reason: 'a look ahead is no arrival',
        );
      });

      test('none is asked for the work of jobs that give up all the same, and '
          'who one is asked for stays', () {
        for (final tier in tiers) {
          for (final double local in const <double>[1, 3, 5, 10]) {
            for (final int? loadMs in const <int?>[null, 60000, 120000]) {
              for (final List<int> jobsMs in const <List<int>>[
                <int>[213000, 281000],
                <int>[326000, 214000, 270000, 320000],
                <int>[900000, 100000],
              ]) {
                for (final List<int?> leftS in const <List<int?>>[
                  <int?>[600, 600, 600, 600],
                  <int?>[120, 300, 330, 600],
                  <int?>[null, 600, 200, null],
                ]) {
                  final SchedWorld w = world(
                    tier,
                    jobsMs,
                    local: local,
                    loadMs: loadMs,
                    leftS: leftS,
                  );
                  final (int asked, SchedWorld then) = ask(w, tier.startMs);
                  final Set<String> gone = schedGivingUp(then).keys.toSet();
                  final String at =
                      'S ${tier.s}, speed $local, load $loadMs, $jobsMs, $leftS: '
                      'asked $asked, gone $gone';
                  expect(
                    schedGivingUp(w).keys.toSet().containsAll(gone),
                    isTrue,
                    reason: 'nobody gives up for a machine being asked: $at',
                  );
                  final (int without, _) = ask(
                    _world(w.nodes, <SchedJob>[
                      for (final SchedJob j in w.jobs)
                        if (!gone.contains(j.id)) j,
                    ], running: w.running),
                    tier.startMs,
                  );
                  // The first comes for all that waits together (BUG-7008).
                  if (without < asked && asked > 1) {
                    // More than what stays needs: the last of them keeps
                    // somebody, and those that stay are worth one.
                    expect(without, greaterThan(0), reason: at);
                    expect(
                      schedGivingUp(
                        schedExpecting(w, <String, int>{
                          for (int i = 1; i < asked; i++)
                            'cloud-$i': tier.startMs,
                        }),
                      ).length,
                      greaterThan(gone.length),
                      reason: 'none is for those that go: $at',
                    );
                  }
                  if (asked > 0) {
                    expect(gone.length, lessThan(w.jobs.length), reason: at);
                  }
                }
              }
            }
          }
        }
      });

      test(
        'two jobs that wait 10 min at most, beside an overloaded machine',
        () {
          // Asked for; who gives up as it is, and with those on their way.
          String at(
            int tier,
            List<int?> leftS, {
            List<int> jobsMs = const <int>[213000, 281000],
          }) {
            final SchedWorld w = world(
              tiers[tier],
              jobsMs,
              local: 497 / 168,
              loadMs: 123000,
              leftS: leftS,
            );
            final (int asked, SchedWorld then) = ask(w, tiers[tier].startMs);
            return '$asked ${schedGivingUp(w).keys} '
                '${schedGivingUp(then).keys}';
          }

          // What it was: one asked for, and J1 ended in the same round. Of J0
          // alone one that takes 21 min to be of use saves less than that.
          expect(at(0, const <int?>[600, 600]), '0 (J1) (J1)');
          expect(at(1, const <int?>[600, 600]), '2 (J1) ()');
          // 200 s are left and one is there in 210.
          expect(at(1, const <int?>[600, 200]), '1 (J1) (J1)');
          expect(
            at(0, const <int?>[600, 200], jobsMs: const <int>[20000, 281000]),
            '0 (J1) (J1)',
          );
          // The first comes for all that waits, 15 min here and more: J1 goes,
          // its kind comes again (BUG-7008).
          expect(
            at(1, const <int?>[600, 200], jobsMs: const <int>[20000, 281000]),
            '1 (J1) (J1)',
          );
        },
      );

      (int, int, int) limited(
        int tier,
        int jobs,
        int ms, {
        required double local,
        int? left = 600,
      }) {
        final SchedWorld w = world(
          tiers[tier],
          List<int>.filled(jobs, ms),
          local: local,
          loadMs: 123000,
          ranS: 100,
          clouds: 8,
          leftS: List<int?>.filled(jobs, left),
        );
        final (int asked, SchedWorld then) = ask(w, tiers[tier].startMs);
        return (asked, schedGivingUp(w).length, schedGivingUp(then).length);
      }

      test('many jobs that each keep a machine busy for less than its start: '
          'several together are worth asking for', () {
        // By what the next one alone would keep, none was asked for (asked,
        // giving up without, giving up with them).
        expect(limited(0, 12, 300000, local: 2.96), (3, 11, 8));
        expect(limited(0, 20, 200000, local: 2.96), (5, 19, 14));
        expect(limited(1, 20, 200000, local: 1), (8, 19, 9));
        expect(limited(1, 8, 200000, local: 1), (3, 7, 2));
        // 48 min of work here, a little more than twice the 21 to start one: the
        // first is worth that together, though it keeps a single job (BUG-7008).
        expect(limited(0, 4, 200000, local: 2.96), (1, 3, 2));
        // Not at any price.
        expect(limited(0, 3, 200000, local: 2.96), (0, 2, 2));
        expect(limited(0, 4, 60000, local: 2.96), (0, 3, 3));
      });

      test('more jobs of the same kind never get fewer machines, nor more than '
          'they would without a limit', () {
        for (final int tier in <int>[0, 1]) {
          for (final double local in const <double>[1, 2.96, 6]) {
            for (final int ms in const <int>[60000, 200000, 300000]) {
              int most = 0;
              for (final int jobs in const <int>[1, 2, 3, 4, 5, 6, 8, 11, 15]) {
                final (int asked, int before, int after) = limited(
                  tier,
                  jobs,
                  ms,
                  local: local,
                );
                final (int free, _, _) = limited(
                  tier,
                  jobs,
                  ms,
                  local: local,
                  left: null,
                );
                final String at =
                    'S ${tiers[tier].s}, speed $local, $jobs x $ms: asked '
                    '$asked, without a limit $free, gone $before then $after';
                expect(asked, greaterThanOrEqualTo(most), reason: at);
                expect(asked, lessThanOrEqualTo(free), reason: at);
                if (asked > 0 && before > 0) {
                  expect(after, lessThan(before), reason: at);
                }
                most = asked;
              }
            }
          }
        }
      });

      test('a machine of the cloud that would start it now has the first batch '
          'of a job that cannot wait, and all the others of that round', () {
        List<String> starts(
          int? left, {
          required double local,
          int up = 1,
          int busy = 0,
        }) {
          final SchedWorld w = world(
            // One that nobody was ready on yet costs more than a slot here.
            tiers[0],
            const <int>[1800000],
            local: local,
            loadMs: 60000,
            ranS: null,
            leftS: <int?>[left],
            up: up,
          );
          return <String>[
            for (final SchedPlacement p in schedPlace(
              _world(
                w.nodes,
                w.jobs,
                running: <SchedRunning>[
                  for (int i = 1; i <= busy; i++)
                    _run('b$i', 'other', 'cloud-$i', 0, estMs: 300000),
                ],
              ),
            ))
              p.node,
          ];
        }

        for (final double local in const <double>[1, 3, 10]) {
          for (final int up in const <int>[1, 3]) {
            final List<String> clouds = <String>[
              for (int i = 1; i <= up; i++) 'cloud-$i',
            ];
            expect(starts(null, local: local, up: up), clouds);
            expect(starts(600, local: local, up: up), clouds);
          }
          expect(starts(600, local: local, up: 3, busy: 2), <String>[
            'cloud-3',
          ]);
          // None is free: one batch here, and no more.
          expect(starts(600, local: local, busy: 1), <String>[kSchedLocalNode]);
          expect(starts(null, local: local, busy: 1), isEmpty);
        }
      });

      test('only the first batch of a job that cannot wait is work for this '
          'machine once others are on their way', () {
        int asked(int? left) => ask(
          world(
            tiers[1],
            const <int>[1200000],
            loadMs: 123000,
            ranS: 100,
            leftS: <int?>[left],
          ),
          tiers[1].startMs,
        ).$1;
        // It was one, all of it being counted as done here.
        expect((asked(null), asked(600)), (3, 3));
      });

      test(
        'a first batch that cannot wait starts in a free slot here, whatever '
        'is on its way',
        () {
          List<String> starts(int? left) => <String>[
            for (final SchedPlacement p in schedPlace(
              schedExpecting(
                world(
                  tiers[1],
                  const <int>[3600000],
                  ranS: null,
                  leftS: <int?>[left],
                ),
                const <String, int>{'cloud-1': 210000},
              ),
            ))
              p.node,
          ];
          expect(starts(null), isEmpty);
          expect(starts(600), <String>[kSchedLocalNode]);
        },
      );

      test('compiling is work for a new machine too, not a slow machine here', () {
        int asked(
          int tier,
          List<int> jobsMs, {
          int? loadMs,
          double local = 1,
        }) => ask(
          world(tiers[tier], jobsMs, local: local, loadMs: loadMs, ranS: null),
          tiers[tier].startMs,
        ).$1;
        // One suite of 20 s that is at it for 130 s: speed 6.5 and compiling as
        // nothing, or speed 1 and 110 s of compiling.
        for (final int tier in <int>[0, 1]) {
          expect(asked(tier, const <int>[400000], loadMs: 110000), 0);
        }
        expect(asked(1, const <int>[400000], local: 6.5), greaterThan(0));
        // It does take its time: many small batches are more than their tests.
        final List<int> small = List<int>.filled(30, 20000);
        expect(asked(1, small), 0);
        expect(asked(1, small, loadMs: 60000), greaterThan(0));
      });

      test('how many are asked for the load of 2026-12-30 depends on S', () {
        const List<int> jobsMs = <int>[326000, 214000, 270000, 320000];
        int asked(int tier) => ask(
          world(tiers[tier], jobsMs, local: 497 / 168, loadMs: 123000),
          tiers[tier].startMs,
        ).$1;
        expect((asked(0), asked(1)), (1, 3));
      });
    });

    test('those there count, slower ones need more, a longer start fewer', () {
      expect(asked(60, there: 4), 0);
      expect(asked(120, there: 4), 6);
      expect(asked(60, speed: 2), 14);
      expect(asked(120, freshS: 90), 16);
      expect(asked(60, freshS: 690), 3);
      expect(asked(0), 0);
    });
  });

  group('best slot', () {
    test('earliest finish: faster node wins', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_remote('a', speed: 1.0), _remote('b', speed: 0.5)],
          <SchedJob>[_remoteOne('J', 100000)],
        ),
      );
      expect(ps.single.node, 'b');
      expect(ps.single.estMs, 50000 + kSchedColdPrepareMs);
    });

    test('a warm slot saves the cold prepare and is preferred', () {
      const SchedWorldExtras extras = SchedWorldExtras(
        jobCommit: <String, String>{'J': 'c1'},
      );
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[
            _remote('a'),
            _remote('b', warm: <int, String>{1: 'c1'}),
          ],
          <SchedJob>[_remoteOne('J', 100000)],
        ),
        extras: extras,
      );
      expect(ps.single.node, 'b');
      expect(ps.single.slot, 1);
      expect(ps.single.estMs, 100000);
    });

    group('one cost for every class of node: the estimated run x the '
        "node's price (SchedNode.timePrice; decision pr5182b)", () {
      const SchedWorldExtras warm = SchedWorldExtras(
        jobCommit: <String, String>{'J': 'c1'},
      );
      const Map<int, String> ready = <int, String>{0: 'c1', 1: 'c1'};
      String where(List<SchedNode> nodes, {int weightMs = 100000}) =>
          schedPlace(
            _world(nodes, <SchedJob>[
              _job(
                'J',
                remoteAllowed: true,
                pending: <SchedUnit>[_u(1, weightMs)],
              ),
            ]),
            extras: warm,
          ).single.node;

      test('this machine takes what may go elsewhere only when it is faster '
          'than the best remote slot by more than kSchedLocalTimePrice', () {
        String at(double localSpeed) => where(<SchedNode>[
          _local(speed: localSpeed),
          _remote('r', warm: ready),
        ]);
        expect(kSchedLocalTimePrice, 2.0);
        expect(at(1), 'r', reason: 'as fast: the remote');
        expect(at(0.51), 'r', reason: 'not yet twice as fast');
        expect(at(0.5), 'r', reason: 'a tie goes to the cheaper node');
        expect(at(0.49), kSchedLocalNode, reason: 'more than twice as fast');
      });

      test('a standby remote likewise, by kSchedStandbyTimePrice; and this '
          'machine against a standby one by the two prices', () {
        String at(double spareSpeed) => where(<SchedNode>[
          _remote('a-spare', standby: true, speed: spareSpeed, warm: ready),
          _remote('r', warm: ready),
        ]);
        expect(kSchedStandbyTimePrice, 1.5);
        expect(at(1), 'r');
        expect(at(0.67), 'r');
        expect(at(0.66), 'a-spare');
        // 1.5 x 100 s on the standby node, 2 x 70 s here.
        expect(
          where(<SchedNode>[
            _local(speed: 0.7),
            _remote('spare', standby: true, warm: ready),
          ]),
          kSchedLocalNode,
        );
        expect(
          where(<SchedNode>[
            _local(speed: 0.8),
            _remote('spare', standby: true, warm: ready),
          ]),
          'spare',
        );
      });

      test("a remote slot's cold start is part of its run: a short job of "
          'any kind stays here rather than wait 20 s for a checkout '
          '(review of #5182: strict "remotes first" sent it there)', () {
        for (final SchedJobKind kind in SchedJobKind.values) {
          // Its own rule ('another repository\'s cargo').
          if (kind == SchedJobKind.guest) continue;
          String at(int weightMs, {required bool warmSlot}) => schedPlace(
            _world(
              <SchedNode>[
                _local(),
                _remote('z', warm: warmSlot ? ready : const <int, String>{}),
              ],
              <SchedJob>[
                _job(
                  'J',
                  kind: kind,
                  light: kind == SchedJobKind.analyze,
                  remoteAllowed: true,
                  pending: <SchedUnit>[_u(1, weightMs)],
                ),
              ],
            ),
            extras: warm,
          ).single.node;
          // 3 s: 6 s at this machine's price, 23 s on the cold slot.
          expect(at(3000, warmSlot: false), kSchedLocalNode, reason: kind.name);
          expect(at(3000, warmSlot: true), 'z', reason: kind.name);
          // 60 s: 120 s at this machine's price, 80 s on the cold slot.
          expect(at(60000, warmSlot: false), 'z', reason: kind.name);
        }
      });

      test('one round fills the remote slots, then this machine takes what '
          'is left: it is not left idle for a remote slot that would end '
          'the job later', () {
        final List<SchedPlacement> ps = schedPlace(
          _world(
            <SchedNode>[_local(), _remote('z', warm: ready)],
            <SchedJob>[
              for (final String id in <String>['a', 'b', 'c'])
                _job(
                  id,
                  remoteAllowed: true,
                  pending: <SchedUnit>[_u(1, 100000)],
                ),
            ],
          ),
          extras: const SchedWorldExtras(
            jobCommit: <String, String>{'a': 'c1', 'b': 'c1', 'c': 'c1'},
          ),
        );
        expect(ps.map((SchedPlacement p) => p.node), <String>[
          'z',
          'z',
          kSchedLocalNode,
        ]);
      });

      test('a standby remote listed first does not go before a regular one '
          'of the same speed; this machine comes after both', () {
        final List<SchedPlacement> ps = schedPlace(
          _world(
            <SchedNode>[
              _local(),
              _remote('a', slots: 1, standby: true, warm: ready),
              _remote('z', slots: 1, warm: ready),
            ],
            <SchedJob>[
              for (int i = 0; i < 3; i++)
                _job(
                  'j$i',
                  submittedUs: i,
                  remoteAllowed: true,
                  pending: _units(1, 50000),
                ),
            ],
          ),
          extras: const SchedWorldExtras(
            jobCommit: <String, String>{'j0': 'c1', 'j1': 'c1', 'j2': 'c1'},
          ),
        );
        expect(ps.map((SchedPlacement p) => p.node), <String>[
          'z',
          'a',
          kSchedLocalNode,
        ]);
      });
    });
  });

  group('hold back', () {
    const SchedWorldExtras extras = SchedWorldExtras(
      jobCommit: <String, String>{'J': 'c'},
    );
    List<SchedNode> nodes() => <SchedNode>[
      _remote('fast', slots: 1, speed: 0.25, warm: <int, String>{0: 'c'}),
      _remote('slow', slots: 1, warm: <int, String>{0: 'c'}),
    ];

    test('a single unit waits for a busy node that would finish earlier', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          nodes(),
          <SchedJob>[_remoteOne('J', 100000)],
          running: <SchedRunning>[_run('x', 'X', 'fast', 0, estMs: 10000)],
        ),
        extras: extras,
      );
      expect(ps, isEmpty);
    });

    test('it starts now when waiting would not pay', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          nodes(),
          <SchedJob>[_remoteOne('J', 100000)],
          running: <SchedRunning>[_run('x', 'X', 'fast', 0, estMs: 90000)],
        ),
        extras: extras,
      );
      expect(ps.single.node, 'slow');
    });

    test('a free slot is given up for a busy node only when that ends the '
        'job sooner and costs no more (the cost of best slot, the wait '
        'added)', () {
      const SchedWorldExtras warm = SchedWorldExtras(
        jobCommit: <String, String>{'J': 'c1'},
      );
      SchedJob one() =>
          _job('J', remoteAllowed: true, pending: <SchedUnit>[_u(1, 100000)]);
      // A free remote slot (100 s), this machine busy for 10 s more.
      List<SchedPlacement> busyHere(double localSpeed) => schedPlace(
        _world(
          <SchedNode>[
            _local(slots: 1, speed: localSpeed),
            _remote('z', warm: <int, String>{0: 'c1', 1: 'c1'}),
          ],
          <SchedJob>[one()],
          running: <SchedRunning>[
            _run('t', 'X', kSchedLocalNode, 0, estMs: 10000),
          ],
        ),
        extras: warm,
      );
      // 50 s instead of 100 s, and 10 s + 2 x 40 s < 100 s: wait for it.
      expect(busyHere(0.4), isEmpty);
      // 60 s instead of 100 s, but 10 s + 2 x 50 s > 100 s: sooner is not
      // worth this machine's price, the remote now.
      expect(busyHere(0.5).single.node, 'z');

      // This machine free (100 s), the remote's one slot busy.
      List<SchedPlacement> busyThere(int leftMs, double speed) => schedPlace(
        _world(
          <SchedNode>[
            _local(),
            _remote('z', slots: 1, speed: speed, warm: <int, String>{0: 'c1'}),
          ],
          <SchedJob>[one()],
          running: <SchedRunning>[_run('t', 'X', 'z', 0, estMs: leftMs)],
        ),
        extras: warm,
      );
      // 90 s + 100 s costs less than 2 x 100 s here but ends 90 s later:
      // this machine is not left idle to spare it.
      expect(busyThere(90000, 1).single.node, kSchedLocalNode);
      // 10 s + 25 s: sooner and cheaper, wait.
      expect(busyThere(10000, 0.25), isEmpty);
    });

    group('only this scheduler\'s own task estimates are waited for '
        '(2026-11-30: a one-suite job held back six minutes for a node '
        'another run kept busy)', () {
      // One Windows-only suite: this machine (free, slow) or wight-win
      // (fast, warm).
      SchedJob one({String? prepareKey}) => _job(
        'J',
        pending: <SchedUnit>[
          _u(1, 60000, platforms: <DistPlatform>{DistPlatform.windows}),
        ],
        remoteAllowed: true,
        prepareKey: prepareKey,
      );
      SchedNode win({
        int slots = 1,
        Set<int> busySlots = const <int>{},
        bool healthy = true,
        Set<String> cannotPrepare = const <String>{},
      }) => _remote(
        'wight-win',
        platform: DistPlatform.windows,
        slots: slots,
        speed: 0.25,
        warm: <int, String>{for (int i = 0; i < slots; i++) i: 'c'},
        busySlots: busySlots,
        healthy: healthy,
        cannotPrepare: cannotPrepare,
      );

      test('a run of ours about to end there is worth waiting for', () {
        final List<SchedPlacement> ps = schedPlace(
          _world(
            <SchedNode>[_local(slots: 1), win()],
            <SchedJob>[one()],
            running: <SchedRunning>[
              _run('x', 'X', 'wight-win', 0, estMs: 10000),
            ],
          ),
          extras: extras,
        );
        expect(ps, isEmpty);
      });

      test('a slot someone else holds (busy) is not: it runs here now', () {
        final List<SchedPlacement> ps = schedPlace(
          _world(
            <SchedNode>[
              _local(slots: 1),
              win(busySlots: <int>{0}),
            ],
            <SchedJob>[one()],
          ),
          extras: extras,
        );
        expect(ps.single.node, kSchedLocalNode);
      });

      test('nor is a node that is unhealthy or failed to prepare the job, '
          'whatever of ours runs there', () {
        for (final SchedNode n in <SchedNode>[
          win(healthy: false),
          win(cannotPrepare: <String>{'pk'}),
        ]) {
          final List<SchedPlacement> ps = schedPlace(
            _world(
              <SchedNode>[_local(slots: 1), n],
              <SchedJob>[one(prepareKey: 'pk')],
              running: <SchedRunning>[
                _run('x', 'X', 'wight-win', 0, estMs: 10000),
              ],
            ),
            extras: extras,
          );
          expect(ps.single.node, kSchedLocalNode, reason: n.unhealthyWhy);
        }
      });

      test('a busy slot is never taken; a run of ours on another slot of the '
          'node is still waited for', () {
        final List<SchedPlacement> free = schedPlace(
          _world(
            <SchedNode>[
              _local(slots: 1),
              win(slots: 2, busySlots: <int>{0}),
            ],
            <SchedJob>[one()],
          ),
          extras: extras,
        );
        expect(free.single.node, 'wight-win');
        expect(free.single.slot, 1);
        final List<SchedPlacement> held = schedPlace(
          _world(
            <SchedNode>[
              _local(slots: 1),
              win(slots: 2, busySlots: <int>{0}),
            ],
            <SchedJob>[one()],
            running: <SchedRunning>[
              _run('x', 'X', 'wight-win', 1, estMs: 10000),
            ],
          ),
          extras: extras,
        );
        expect(held, isEmpty);
      });

      test('the ETA does not count on a busy slot freeing', () {
        final SchedJob j = _job(
          'J',
          pending: one().pending,
          localAllowed: false,
          remoteAllowed: true,
        );
        expect(
          schedEta(
            _world(
              <SchedNode>[
                win(busySlots: <int>{0}),
              ],
              <SchedJob>[j],
            ),
            'J',
            extras: extras,
          ),
          isNull,
        );
      });
    });

    test('jobs with more than one unit do not hold back', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          nodes(),
          <SchedJob>[
            _job(
              'J',
              localAllowed: false,
              remoteAllowed: true,
              pending: <SchedUnit>[_u(1, 100000), _u(2, 100000)],
            ),
          ],
          running: <SchedRunning>[_run('x', 'X', 'fast', 0, estMs: 10000)],
        ),
        extras: extras,
      );
      expect(ps.single.node, 'slow');
    });
  });

  group('batch size', () {
    const SchedWorldExtras extras = SchedWorldExtras(
      jobCommit: <String, String>{'J': 'c'},
    );

    List<SchedPlacement> placeOnMac({
      required double macSpeed,
      required bool alsoRunningElsewhere,
    }) => schedPlace(
      _world(
        <SchedNode>[
          _remote(
            'mac',
            platform: DistPlatform.macos,
            slots: 1,
            speed: macSpeed,
            warm: <int, String>{0: 'c'},
          ),
          _remote('linux', slots: 1, warm: <int, String>{0: 'c'}),
        ],
        <SchedJob>[
          _job(
            'J',
            localAllowed: false,
            remoteAllowed: true,
            pending: _units(24, 10000),
            running: alsoRunningElsewhere ? 1 : 0,
          ),
        ],
        running: <SchedRunning>[
          if (alsoRunningElsewhere) _run('j0', 'J', 'linux', 0, estMs: 300000),
          if (!alsoRunningElsewhere) _run('x', 'X', 'linux', 0, estMs: 300000),
        ],
      ),
      extras: extras,
    );

    test('more participating nodes: smaller batches', () {
      // 240 s eligible; alone: half of it; next to an equal node: a quarter.
      expect(
        placeOnMac(
          macSpeed: 1.0,
          alsoRunningElsewhere: false,
        ).single.units.length,
        12,
      );
      expect(
        placeOnMac(
          macSpeed: 1.0,
          alsoRunningElsewhere: true,
        ).single.units.length,
        6,
      );
    });

    test('faster node: a bigger share', () {
      // share = (1/f) / (1 + 1/f): f 0.5 -> 2/3 (80 s), f 2.0 -> 1/3 (40 s).
      final SchedPlacement fast = placeOnMac(
        macSpeed: 0.5,
        alsoRunningElsewhere: true,
      ).single;
      expect(fast.units.length, 8);
      expect(fast.estMs, 40000);
      expect(
        placeOnMac(
          macSpeed: 2.0,
          alsoRunningElsewhere: true,
        ).single.units.length,
        4,
      );
    });

    test('pinned first, heaviest first, at least one unit', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(slots: 1)],
          <SchedJob>[
            _job(
              'J',
              pending: <SchedUnit>[
                _u(1, 1000),
                _u(2, 2000000),
                _u(3, 500, platforms: <DistPlatform>{DistPlatform.windows}),
              ],
            ),
          ],
        ),
      );
      // Budget is capped at 4 min: the pinned unit, then the over-budget
      // heavy one is skipped, then the small one.
      expect(ps.single.units, <int>[3, 1]);
      final List<SchedPlacement> heavy = schedPlace(
        _world(
          <SchedNode>[_local(slots: 1)],
          <SchedJob>[
            _job('J', pending: <SchedUnit>[_u(2, 2000000), _u(4, 1900000)]),
          ],
        ),
      );
      expect(heavy.single.units, <int>[2]);
    });
  });

  group('memory reservation', () {
    List<SchedPlacement> place(int blockedForUs) => schedPlace(
      _world(
        <SchedNode>[_local(memBudgetMb: 10000)],
        <SchedJob>[
          _job(
            'R',
            pending: _units(10, 10000),
            memMb: 6000,
            blockedSinceUs: _now - blockedForUs,
          ),
          _job(
            'S',
            submittedUs: 10,
            pending: <SchedUnit>[_u(1, 1000)],
            memMb: 3000,
          ),
        ],
        running: <SchedRunning>[
          _run('x', 'X', kSchedLocalNode, 0, memMb: 6000, estMs: 600000),
        ],
      ),
    );

    test('blocked past kSchedReserveAfter: others keep its share free', () {
      expect(place(kSchedReserveAfter.inMicroseconds + _sec), isEmpty);
    });

    test('blocked for less: others may go ahead', () {
      expect(place(kSchedReserveAfter.inMicroseconds - _sec).single.job, 'S');
    });

    // 2027-01-02: with a round worked out again for every job in the line, two
    // thirds of a day played with urgent work was this question.
    test('what each of a line waits for is what it is told by itself, and the '
        'daemon asks for the whole line at once', () {
      final SchedWorld world = _world(
        <SchedNode>[_local(), _remote('mac', slots: 1)],
        <SchedJob>[
          for (int i = 0; i < 6; i++)
            _job(
              'J$i',
              submittedUs: i,
              remoteAllowed: i.isEven,
              memMb: 3000 + 2500 * i,
              pending: _units(3, 60000),
            ),
        ],
        running: <SchedRunning>[
          _run('t1', 'other', kSchedLocalNode, 0, estMs: 60000),
        ],
      );
      final List<SchedNodeWait> Function(String job) line = schedWaitsIn(world);
      List<String> told(List<SchedNodeWait> waits) => <String>[
        for (final SchedNodeWait w in waits)
          '${w.node} ${w.kind.name} ${w.why}',
      ];
      for (int round = 0; round < 2; round++) {
        for (final SchedJob j in world.jobs) {
          expect(told(line(j.id)), told(schedWaits(world, j.id)));
        }
      }
      expect(world.jobs.expand((SchedJob j) => line(j.id)), isNotEmpty);
      expect(line('gone'), isEmpty);
      expect(
        File('tool/sched/sched_daemon.dart').readAsStringSync(),
        isNot(contains('schedWaits(')),
      );
    });

    test('the clock starts at the first memory block and runs on', () {
      expect(
        schedBlockedSince(previousUs: null, memoryBlocked: false, nowUs: _now),
        isNull,
      );
      final int? first = schedBlockedSince(
        previousUs: null,
        memoryBlocked: true,
        nowUs: _now,
      );
      expect(first, _now);
      // Small jobs took the slots first: the reason is "slots busy" for a
      // round, the clock is not reset (else a stream of small jobs starves
      // the big one forever).
      expect(
        schedBlockedSince(
          previousUs: first,
          memoryBlocked: false,
          nowUs: _now + 60 * _sec,
        ),
        first,
      );
      expect(
        schedBlockedSince(
          previousUs: first,
          memoryBlocked: true,
          nowUs: _now + 120 * _sec,
        ),
        first,
      );
    });

    test('a job booking more than the whole budget reserves nothing: it '
        'cannot run here, others go ahead', () {
      final SchedWorld world = _world(
        <SchedNode>[_local(memBudgetMb: 10000)],
        <SchedJob>[
          _job(
            'R',
            pending: <SchedUnit>[_u(1, 10000)],
            memMb: 12000,
            memMeasured: true,
            blockedSinceUs: _now - 10 * 60 * _sec,
          ),
          _job(
            'S',
            submittedUs: 10,
            pending: <SchedUnit>[_u(2, 1000)],
            memMb: 1000,
          ),
        ],
        running: <SchedRunning>[
          _run('x', 'X', kSchedLocalNode, 0, memMb: 1000, estMs: 600000),
        ],
      );
      expect(schedPlace(world).single.job, 'S');
      expect(schedWaits(world, 'R').single.kind, SchedWaitKind.cannot);
    });

    test('the reserving job itself starts when its memory frees', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedNode>[_local(memBudgetMb: 10000)],
          <SchedJob>[
            _job(
              'R',
              pending: <SchedUnit>[_u(1, 10000)],
              memMb: 6000,
              blockedSinceUs: _now - 10 * 60 * _sec,
            ),
          ],
          running: <SchedRunning>[
            _run('x', 'X', kSchedLocalNode, 0, memMb: 3000, estMs: 600000),
          ],
        ),
      );
      expect(ps.single.job, 'R');
    });
  });

  group('speculation', () {
    const SchedWorldExtras extras = SchedWorldExtras(
      jobCommit: <String, String>{'T': 'c', 'O': 'c'},
    );
    final SchedUnit tailUnit = _u(1, 300000);

    SchedWorld tail({
      double macSpeed = 0.5,
      int startedAgoMs = 10000,
      int estMs = 300000,
      List<SchedRunning> extra = const <SchedRunning>[],
      List<SchedJob> others = const <SchedJob>[],
      List<SchedNode> moreNodes = const <SchedNode>[],
      List<SchedUnit>? runningUnits,
      SchedJobKind kind = SchedJobKind.analyze,
    }) => _world(
      <SchedNode>[
        _remote('linux', slots: 1, warm: <int, String>{0: 'c'}),
        _remote(
          'mac',
          platform: DistPlatform.macos,
          slots: 1,
          speed: macSpeed,
          warm: <int, String>{0: 'c'},
        ),
        ...moreNodes,
      ],
      <SchedJob>[
        _job(
          'T',
          kind: kind,
          localAllowed: false,
          remoteAllowed: true,
          running: 1 + extra.length,
          runningSpeculative: extra.length,
          runningUnits: runningUnits ?? <SchedUnit>[tailUnit],
        ),
        ...others,
      ],
      running: <SchedRunning>[
        _run(
          't1',
          'T',
          'linux',
          0,
          units: <int>[1],
          startedUs: _now - startedAgoMs * 1000,
          estMs: estMs,
        ),
        ...extra,
      ],
    );

    test('only jobs whose verdict is a function of their snapshot get '
        'copies: a test batch never (a copy passing first would hide the '
        "original's red or hang; review of #4694)", () {
      for (final SchedJobKind k in SchedJobKind.values) {
        expect(
          schedPlace(tail(kind: k), extras: extras).isNotEmpty,
          schedKindSpeculates(k),
          reason: k.name,
        );
      }
      expect(schedKindSpeculates(SchedJobKind.test), isFalse);
      expect(schedKindSpeculates(SchedJobKind.itest), isFalse);
      expect(schedKindSpeculates(SchedJobKind.analyze), isTrue);
      expect(schedKindSpeculates(SchedJobKind.build), isTrue);
    });

    test('a copy goes to the cheapest slot that gains enough time: a node '
        'with no gain never hides one that has', () {
      List<SchedPlacement> place({
        required double local,
        required double other,
      }) => schedPlace(
        _world(
          <SchedNode>[
            _local(speed: local),
            _remote('source'),
            _remote('other', speed: other, warm: <int, String>{0: 'c'}),
          ],
          <SchedJob>[
            _job(
              'T',
              kind: SchedJobKind.analyze,
              remoteAllowed: true,
              running: 1,
              runningUnits: <SchedUnit>[tailUnit],
            ),
          ],
          running: <SchedRunning>[
            _run('t', 'T', 'source', 0, units: <int>[1], estMs: 300000),
          ],
        ),
        extras: extras,
      );
      // 150 s on the other remote, 2 x 150 s here: the remote, 150 s early.
      expect(place(local: 0.5, other: 0.5).single.node, 'other');
      // 300 s on the other remote costs less than 2 x 200 s here but gains
      // nothing, so it is no candidate: the copy goes here (100 s early),
      // as it would with the other remote gone.
      expect(place(local: 2 / 3, other: 1).single.node, kSchedLocalNode);
      // 2 x 30 s here costs less than 300 s there, and ends 270 s early.
      expect(place(local: 0.1, other: 1).single.node, kSchedLocalNode);
    });

    test('a long tail task gets a copy on a faster free node', () {
      final SchedPlacement p = schedPlace(tail(), extras: extras).single;
      expect(p.duplicateOf, 't1');
      expect(p.node, 'mac');
      expect(p.units, <int>[1]);
      expect(p.estMs, 150000);
    });

    test('a straggler far past its estimate gets a copy (2026-11-30: a '
        'local batch estimated at ~2 min ran 923 s while self-mac sat idle, '
        'because "overdue" read as "ends now")', () {
      // A compile check weighing 100 s on the loaded local machine, running
      // for 600 s; the Mac is free (cold: + 20 s).
      final List<SchedUnit> batch = _units(25, 4000);
      final SchedWorld w = _world(
        <SchedNode>[
          _local(),
          _remote('self-mac', platform: DistPlatform.macos, slots: 2),
        ],
        <SchedJob>[
          _job(
            'J',
            kind: SchedJobKind.build,
            remoteAllowed: true,
            running: 1,
            runningUnits: batch,
          ),
        ],
        running: <SchedRunning>[
          _run(
            't1',
            'J',
            kSchedLocalNode,
            0,
            units: <int>[for (final SchedUnit u in batch) u.id],
            startedUs: _now - 600 * _sec,
            estMs: 100000,
          ),
        ],
      );
      final SchedPlacement p = schedPlace(w).single;
      expect(p.duplicateOf, 't1');
      expect(p.node, 'self-mac');
      expect(p.units.length, 25);
      // The ETA stays optimistic: the overdue task ends now.
      final SchedRunning r = w.running.single;
      expect(schedExpectedEndUs(r, _now), _now + 600 * _sec);
      expect(
        schedExpectedEndUs(r, r.startedUs + 120 * _sec),
        r.startedUs + 150 * _sec,
        reason: 'a little over its estimate: ends by 1.5 x estimate',
      );
      expect(
        schedExpectedEndUs(r, r.startedUs + 50 * _sec),
        r.startedUs + 100 * _sec,
      );
    });

    test('which batches time a node (BUG-6502)', () {
      const SchedTestWork app = SchedTestWork(package: 'fushi');
      SchedUnit unit(int ms, {bool guessed = false}) =>
          SchedUnit(id: ms, path: 'a', weightMs: ms, guessed: guessed);
      int? sample(
        SchedWork? work, {
        SchedJobKind kind = SchedJobKind.test,
        List<SchedUnit>? units,
      }) => schedSpeedSampleMs(kind, work, units ?? <SchedUnit>[unit(30000)]);

      expect(sample(app), 30000);
      expect(
        sample(
          const SchedTestWork(
            package: 'fushi',
            flutterArgs: <String>['--exclude-tags', 'golden'],
          ),
        ),
        30000,
        reason: 'as the timings were taken',
      );
      expect(sample(const SchedTestWork(package: 'packages/x')), isNull);
      expect(
        sample(const SchedTestWork(package: 'fushi', coverage: true)),
        isNull,
      );
      expect(
        sample(const SchedTestWork(package: 'fushi', concurrency: 1)),
        isNull,
      );
      expect(
        sample(
          const SchedTestWork(
            package: 'fushi',
            flutterArgs: <String>['--exclude-tags=golden', '--name', 'x'],
          ),
        ),
        isNull,
      );
      expect(
        sample(app, units: <SchedUnit>[unit(30000), unit(9000, guessed: true)]),
        39000,
      );
      expect(
        sample(
          app,
          units: <SchedUnit>[unit(30000), unit(11000, guessed: true)],
        ),
        isNull,
      );
      expect(sample(app, units: <SchedUnit>[unit(19999)]), isNull);
      expect(
        schedSpeedWeightMs(SchedJobKind.test, app, <SchedUnit>[unit(19999)]),
        19999,
        reason: 'one running still shows a load',
      );
      expect(sample(null), isNull);
      expect(sample(null, kind: SchedJobKind.analyze), isNull);
      expect(sample(app, kind: SchedJobKind.itest), 30000);
    });

    test('the most a batch should weigh: a guess counts for more than almost '
        'any suite takes (BUG-6921)', () {
      const SchedTestWork app = SchedTestWork(package: 'fushi');
      SchedUnit unit(int ms, {bool guessed = false}) =>
          SchedUnit(id: ms, path: 'a', weightMs: ms, guessed: guessed);
      int? most(SchedWork? work, List<SchedUnit> units) =>
          schedSpeedMostWeightMs(SchedJobKind.test, work, units);

      // The six of 2026-12-30, which ran for 563 s.
      expect(
        most(app, <SchedUnit>[
          unit(700),
          unit(400),
          unit(100),
          unit(101),
          unit(1500, guessed: true),
          unit(4000, guessed: true),
        ]),
        1301 + 2 * kSchedGuessMostMs,
      );
      expect(
        most(app, <SchedUnit>[unit(60000), unit(1000, guessed: true)]),
        61000,
        reason: 'as it is where it times the node both ways',
      );
      expect(most(app, <SchedUnit>[unit(90000, guessed: true)]), 90000);
      for (final SchedWork? other in <SchedWork?>[
        null,
        const SchedTestWork(package: 'packages/x'),
        const SchedTestWork(package: 'fushi', coverage: true),
      ]) {
        expect(most(other, <SchedUnit>[unit(1000, guessed: true)]), isNull);
      }
    });

    test('schedLiveSpeed: a running batch slower than the measured speed '
        'corrects it at once', () {
      expect(schedLiveSpeed(1.0, const <({int ranMs, int weightMs})>[]), 1.0);
      expect(
        schedLiveSpeed(1.0, const <({int ranMs, int weightMs})>[
          (ranMs: 923000, weightMs: 100000),
          (ranMs: 10000, weightMs: 100000),
        ]),
        closeTo(9.23, 1e-9),
      );
      expect(
        schedLiveSpeed(2.0, const <({int ranMs, int weightMs})>[
          (ranMs: 50000, weightMs: 100000),
        ]),
        2.0,
        reason: 'a batch still within the measured pace says nothing',
      );
    });

    test('not when the task is nearly done', () {
      expect(
        schedPlace(tail(startedAgoMs: 220000), extras: extras),
        isEmpty,
        reason: '80 s left < kSchedSpeculateMinMs',
      );
    });

    test('not when the copy would not gain enough', () {
      expect(schedPlace(tail(macSpeed: 0.9), extras: extras), isEmpty);
    });

    test('at most one copy per task; never copies of copies', () {
      expect(
        schedPlace(
          tail(
            moreNodes: <SchedNode>[
              _remote('pc', slots: 1, speed: 0.3, warm: <int, String>{0: 'c'}),
            ],
            extra: <SchedRunning>[
              _run(
                'c1',
                'T',
                'pc',
                0,
                units: <int>[1],
                startedUs: _now - 10000000,
                estMs: 600000,
                duplicateOf: 't1',
              ),
            ],
          ),
          extras: extras,
        ),
        isEmpty,
      );
      // A lone copy (its original ended elsewhere in the books) is not copied.
      final SchedWorld onlyCopy = _world(
        <SchedNode>[
          _remote('linux', slots: 1),
          _remote('mac', slots: 1, speed: 0.1),
        ],
        <SchedJob>[
          _job(
            'T',
            kind: SchedJobKind.analyze,
            localAllowed: false,
            remoteAllowed: true,
            running: 1,
            runningSpeculative: 1,
            runningUnits: <SchedUnit>[tailUnit],
          ),
        ],
        running: <SchedRunning>[
          _run(
            'c1',
            'T',
            'linux',
            0,
            units: <int>[1],
            estMs: 600000,
            duplicateOf: 't0',
          ),
        ],
      );
      expect(schedPlace(onlyCopy), isEmpty);
    });

    test('not while the job still has pending units', () {
      final SchedWorld w = tail();
      final SchedWorld pending = _world(w.nodes, <SchedJob>[
        _job(
          'T',
          kind: SchedJobKind.analyze,
          localAllowed: false,
          remoteAllowed: true,
          running: 1,
          pending: <SchedUnit>[
            _u(2, 1000, platforms: <DistPlatform>{DistPlatform.windows}),
          ],
          runningUnits: <SchedUnit>[tailUnit],
        ),
      ], running: w.running);
      expect(schedPlace(pending, extras: extras), isEmpty);
    });

    test('not on a slot another job could use', () {
      // O is held back (a busy faster node frees soon) but could use mac.
      final List<SchedPlacement> ps = schedPlace(
        tail(
          moreNodes: <SchedNode>[
            _remote('fast', slots: 1, speed: 0.1, warm: <int, String>{0: 'c'}),
          ],
          extra: const <SchedRunning>[],
          others: <SchedJob>[_remoteOne('O', 100000)],
        ),
        extras: extras,
      );
      expect(ps.where((SchedPlacement p) => p.job == 'O'), isNotEmpty);
      final List<SchedPlacement> held = schedPlace(
        _world(
          <SchedNode>[
            ...tail().nodes,
            _remote('fast', slots: 1, speed: 0.1, warm: <int, String>{0: 'c'}),
          ],
          <SchedJob>[...tail().jobs, _remoteOne('O', 100000)],
          running: <SchedRunning>[
            ...tail().running,
            _run('z', 'Z', 'fast', 0, estMs: 5000),
          ],
        ),
        extras: extras,
      );
      expect(held, isEmpty, reason: 'O waits for fast; mac stays O\'s');
    });

    test('never on the same node, never without unit facts', () {
      expect(
        schedPlace(
          _world(
            <SchedNode>[_remote('linux', slots: 2)],
            tail().jobs,
            running: tail().running,
          ),
          extras: extras,
        ),
        isEmpty,
      );
      expect(
        schedPlace(tail(runningUnits: const <SchedUnit>[]), extras: extras),
        isEmpty,
      );
    });
  });

  group('schedEta', () {
    test('null when it can start now', () {
      final SchedWorld w = _world(
        <SchedNode>[_local()],
        <SchedJob>[
          _job('J', pending: <SchedUnit>[_u(1, 1000)]),
        ],
      );
      expect(schedEta(w, 'J'), isNull);
    });

    test('waits for the running task to end', () {
      final SchedWorld w = _world(
        <SchedNode>[_local(slots: 1)],
        <SchedJob>[
          _job('J', pending: <SchedUnit>[_u(1, 1000)]),
        ],
        running: <SchedRunning>[
          _run(
            'x',
            'X',
            kSchedLocalNode,
            0,
            startedUs: _now - 30 * _sec,
            estMs: 60000,
          ),
        ],
      );
      expect(schedEta(w, 'J'), const Duration(seconds: 30));
    });

    test('an overdue task is taken to end now', () {
      final SchedWorld w = _world(
        <SchedNode>[_local(slots: 1)],
        <SchedJob>[
          _job('J', pending: <SchedUnit>[_u(1, 1000)]),
        ],
        running: <SchedRunning>[
          _run(
            'x',
            'X',
            kSchedLocalNode,
            0,
            startedUs: _now - 120 * _sec,
            estMs: 60000,
          ),
        ],
      );
      expect(schedEta(w, 'J'), Duration.zero);
    });

    test('counts the jobs placed before it', () {
      final SchedWorld w = _world(
        <SchedNode>[_local(slots: 1)],
        <SchedJob>[
          _job('A', pending: <SchedUnit>[_u(1, 50000)]),
          _job('B', submittedUs: 1, pending: <SchedUnit>[_u(1, 20000)]),
        ],
        running: <SchedRunning>[
          _run('x', 'X', kSchedLocalNode, 0, estMs: 10000),
        ],
      );
      expect(schedEta(w, 'A'), const Duration(seconds: 30));
      expect(schedEta(w, 'B'), const Duration(seconds: 10));
    });

    test('null when no node can ever serve it', () {
      final SchedWorld w = _world(
        <SchedNode>[_local()],
        <SchedJob>[
          _job(
            'J',
            pending: <SchedUnit>[
              _u(1, 1000, platforms: <DistPlatform>{DistPlatform.macos}),
            ],
          ),
        ],
      );
      expect(schedEta(w, 'J'), isNull);
    });

    test('null when foreign holders block forever and nothing runs', () {
      final SchedWorld w = _world(
        <SchedNode>[_local(slots: 2, foreignSlots: 2)],
        <SchedJob>[
          _job('J', pending: <SchedUnit>[_u(1, 1000)]),
        ],
      );
      expect(schedEta(w, 'J'), isNull);
    });

    test('null for an unknown job', () {
      expect(
        schedEta(_world(<SchedNode>[_local()], const <SchedJob>[]), 'nope'),
        isNull,
      );
    });

    test('multiple booting cloud machines respect staggered arrivals and clear '
        'stale warm checkouts from earlier boots', () {
      const SchedWorldExtras extras = SchedWorldExtras(
        jobCommit: <String, String>{'J1': 'c', 'J2': 'c', 'J3': 'c'},
      );
      final SchedWorld w = schedExpecting(
        _world(
          <SchedNode>[
            _remote(
              'cloud-1',
              slots: 1,
              cloud: true,
              healthy: false,
              flutterVersion: null,
              freshPrepareMs: 600000,
              warm: const <int, String>{0: 'c'},
            ),
            _remote(
              'cloud-2',
              slots: 1,
              cloud: true,
              healthy: false,
              flutterVersion: null,
              freshPrepareMs: 600000,
              warm: const <int, String>{0: 'c'},
            ),
          ],
          <SchedJob>[
            _job(
              'J1',
              submittedUs: 0,
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              pending: <SchedUnit>[_u(1, 120000)],
            ),
            _job(
              'J2',
              submittedUs: 1,
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              pending: <SchedUnit>[_u(2, 120000)],
            ),
            _job(
              'J3',
              submittedUs: 2,
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              pending: <SchedUnit>[_u(3, 120000)],
            ),
          ],
        ),
        const <String, int>{'cloud-1': 180000, 'cloud-2': 360000},
      );
      expect(schedEta(w, 'J1', extras: extras), const Duration(minutes: 3));
      expect(schedEta(w, 'J2', extras: extras), const Duration(minutes: 6));
      // J3 waits for cloud-1 to arrive (3 min), fresh-prepare (10 min) and
      // run J1 (2 min); stale warm commit 'c' from a dead machine must not
      // skip the 10 min fresh prepare.
      expect(schedEta(w, 'J3', extras: extras), const Duration(minutes: 15));
    });

    test('mixed online and booting cloud machines use each arrival delay, and '
        'timed-out or unasked clouds contribute no arrival', () {
      final SchedWorld w = schedExpecting(
        _world(
          <SchedNode>[
            _remote('cloud-1', slots: 1, cloud: true, freshPrepareMs: 600000),
            _remote(
              'cloud-2',
              slots: 1,
              cloud: true,
              healthy: false,
              flutterVersion: null,
              freshPrepareMs: 600000,
            ),
            _remote(
              'cloud-3',
              slots: 1,
              cloud: true,
              healthy: false,
              flutterVersion: null,
              freshPrepareMs: 600000,
            ),
            _remote(
              'cloud-4',
              slots: 1,
              cloud: true,
              healthy: false,
              flutterVersion: null,
            ),
          ],
          <SchedJob>[
            _job(
              'J1',
              submittedUs: 0,
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              pending: <SchedUnit>[_u(1, 60000)],
            ),
            _job(
              'J2',
              submittedUs: 1,
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              pending: <SchedUnit>[_u(2, 60000)],
            ),
            _job(
              'J3',
              submittedUs: 2,
              localAllowed: false,
              remoteAllowed: true,
              cloudOk: true,
              pending: <SchedUnit>[_u(3, 60000)],
            ),
          ],
          running: <SchedRunning>[_run('x', 'X', 'cloud-1', 0, estMs: 120000)],
        ),
        const <String, int>{'cloud-2': 300000, 'cloud-3': 480000},
      );
      expect(schedEta(w, 'J1'), const Duration(minutes: 2));
      expect(schedEta(w, 'J2'), const Duration(minutes: 5));
      expect(schedEta(w, 'J3'), const Duration(minutes: 8));

      // All clouds unasked / timed out (arrivingMs == null): no ETA.
      final SchedWorld none = _world(
        <SchedNode>[
          _remote(
            'cloud-1',
            slots: 1,
            cloud: true,
            healthy: false,
            flutterVersion: null,
          ),
          _remote(
            'cloud-2',
            slots: 1,
            cloud: true,
            healthy: false,
            flutterVersion: null,
          ),
        ],
        <SchedJob>[
          _job(
            'J',
            localAllowed: false,
            remoteAllowed: true,
            cloudOk: true,
            pending: <SchedUnit>[_u(1, 60000)],
          ),
        ],
      );
      expect(schedEta(none, 'J'), isNull);
    });

    test('preparing cloud slots whose booked units are reclaimed stay occupied '
        'until preparation ends', () {
      final SchedUnit u1 = _u(1, 30000);
      final SchedUnit u2 = _u(2, 30000);
      final SchedWorld w = _world(
        <SchedNode>[
          _local(slots: 1, attended: false),
          _remote('cloud-1', slots: 1, cloud: true, freshPrepareMs: 600000),
          _remote('cloud-2', slots: 1, cloud: true, freshPrepareMs: 600000),
        ],
        <SchedJob>[
          _job(
            'J1',
            submittedUs: 0,
            localAllowed: true,
            remoteAllowed: true,
            cloudOk: true,
            running: 2,
            runningUnits: <SchedUnit>[u1, u2],
          ),
          _job(
            'J2',
            submittedUs: 1,
            localAllowed: false,
            remoteAllowed: true,
            cloudOk: true,
            pending: <SchedUnit>[_u(3, 60000)],
          ),
        ],
        running: <SchedRunning>[
          _run(
            't1',
            'J1',
            'cloud-1',
            0,
            units: const <int>[1],
            estMs: 630000,
            preparing: (estMs: 600000, units: <SchedUnit>[u1]),
          ),
          _run(
            't2',
            'J1',
            'cloud-2',
            0,
            units: const <int>[2],
            estMs: 630000,
            preparing: (estMs: 600000, units: <SchedUnit>[u2]),
          ),
        ],
      );
      // Local reclaims u1 & u2 (takes 60 s), while cloud-1 and cloud-2 keep
      // getting ready for the full 10 min before J2 can start on either.
      expect(schedEta(w, 'J2'), const Duration(minutes: 10));
    });

    test('overdue preparing cloud slots still account for their unstarted run '
        'after preparation', () {
      final SchedUnit u1 = _u(1, 120000);
      final SchedUnit u2 = _u(2, 120000);
      final SchedWorld w = _world(
        <SchedNode>[
          _remote('cloud-1', slots: 1, cloud: true, freshPrepareMs: 600000),
          _remote('cloud-2', slots: 1, cloud: true, freshPrepareMs: 600000),
        ],
        <SchedJob>[
          _job(
            'J1',
            submittedUs: 0,
            localAllowed: false,
            remoteAllowed: true,
            cloudOk: true,
            running: 2,
            runningUnits: <SchedUnit>[u1, u2],
          ),
          _job(
            'J2',
            submittedUs: 1,
            localAllowed: false,
            remoteAllowed: true,
            cloudOk: true,
            pending: <SchedUnit>[_u(3, 60000)],
          ),
        ],
        running: <SchedRunning>[
          _run(
            't1',
            'J1',
            'cloud-1',
            0,
            units: const <int>[1],
            startedUs: _now - 720 * _sec,
            estMs: 720000,
            preparing: (estMs: 600000, units: <SchedUnit>[u1]),
          ),
          _run(
            't2',
            'J1',
            'cloud-2',
            0,
            units: const <int>[2],
            startedUs: _now - 720 * _sec,
            estMs: 720000,
            preparing: (estMs: 600000, units: <SchedUnit>[u2]),
          ),
        ],
      );
      // Even optimistically (preparing finishes now), each cloud machine still
      // has 2 min of tests (720 s - 600 s) left to run before J2 can start.
      expect(schedEta(w, 'J2'), const Duration(minutes: 2));
    });

    test('schedGivingUp accounts for staggered cloud boot delays across '
        'multiple arriving machines', () {
      final SchedWorld base = _world(
        <SchedNode>[
          _remote(
            'cloud-1',
            slots: 1,
            cloud: true,
            healthy: false,
            flutterVersion: null,
            freshPrepareMs: 600000,
          ),
          _remote(
            'cloud-2',
            slots: 1,
            cloud: true,
            healthy: false,
            flutterVersion: null,
            freshPrepareMs: 600000,
          ),
        ],
        <SchedJob>[
          _job(
            'J1',
            submittedUs: 0,
            localAllowed: false,
            remoteAllowed: true,
            cloudOk: true,
            waitLeft: const Duration(minutes: 4),
            pending: <SchedUnit>[_u(1, 120000)],
          ),
          _job(
            'J2',
            submittedUs: 1,
            localAllowed: false,
            remoteAllowed: true,
            cloudOk: true,
            waitLeft: const Duration(minutes: 4),
            pending: <SchedUnit>[_u(2, 120000)],
          ),
        ],
      );
      final SchedWorld w = schedExpecting(base, const <String, int>{
        'cloud-1': 180000,
        'cloud-2': 360000,
      });
      // J1 fits cloud-1 (3 min <= 4 min); J2 must wait for cloud-2 (6 min > 4 min).
      expect(schedGivingUp(w), <String, Duration?>{
        'J2': const Duration(minutes: 6),
      });
    });
  });

  group('schedNeverPlaceable', () {
    final SchedUnit macOnly = _u(
      1,
      1000,
      platforms: <DistPlatform>{DistPlatform.macos},
    );

    test('a platform no node has', () {
      final String? why = schedNeverPlaceable(
        _job('J', remoteAllowed: true),
        macOnly,
        <SchedNode>[_local(), _remote('linux')],
      );
      expect(why, contains('platform'));
      expect(why, contains('test/s1_test.dart'));
    });

    test('health, unknown Flutter and failed prepares are not forever', () {
      expect(
        schedNeverPlaceable(
          _job('J', remoteAllowed: true, prepareKey: 'k'),
          macOnly,
          <SchedNode>[
            _remote(
              'mac',
              platform: DistPlatform.macos,
              healthy: false,
              flutterVersion: null,
              cannotPrepare: <String>{'k'},
            ),
          ],
        ),
        isNull,
      );
    });

    test('a wrong Flutter version, avoid and job limits are', () {
      final SchedNode mac = _remote('mac', platform: DistPlatform.macos);
      expect(
        schedNeverPlaceable(
          _job('J', remoteAllowed: true),
          macOnly,
          <SchedNode>[
            _remote('mac', platform: DistPlatform.macos, flutterVersion: '1.0'),
          ],
        ),
        contains('Flutter'),
      );
      expect(
        schedNeverPlaceable(
          _job(
            'J',
            remoteAllowed: true,
            avoid: <String, Set<int>>{
              'mac': <int>{1},
            },
          ),
          macOnly,
          <SchedNode>[mac],
        ),
        contains('avoided'),
      );
      expect(
        schedNeverPlaceable(_job('J'), macOnly, <SchedNode>[mac]),
        contains('remote not allowed'),
      );
      expect(
        schedNeverPlaceable(
          _job('J', remoteAllowed: true, nodes: <String>{'other'}),
          macOnly,
          <SchedNode>[mac],
        ),
        isNotNull,
      );
      expect(
        schedNeverPlaceable(
          _job('J', remoteAllowed: true),
          macOnly,
          <SchedNode>[mac],
        ),
        isNull,
      );
    });
  });

  group('schedUnitOutlet: the one judgment of a way out', () {
    final SchedUnit linuxOnly = _u(
      1,
      1000,
      platforms: <DistPlatform>{DistPlatform.linux},
    );

    test('open while a healthy node may take it, slots taken or not', () {
      expect(
        schedUnitOutlet(_job('J', remoteAllowed: true), linuxOnly, <SchedNode>[
          _local(),
          _remote('linux'),
        ]).open,
        isTrue,
      );
    });

    test('a node whose worker found the machine short of memory is only '
        'unavailable for the job, never a "cannot", whatever the need: the '
        'unit is stalled (bounded by kSchedStalledFor), not never placeable; '
        'only a need past the node\'s limit is (review of #4821: a passing '
        'shortage was taken for "cannot" and ended suites NOT RUN)', () {
      final SchedUnit macOnly = _u(
        1,
        1000,
        platforms: <DistPlatform>{DistPlatform.macos},
      );
      final int limit = schedRemoteLimitMb(16384, share: (num: 4, den: 5));
      const String short =
          '7680 MB needed, 8608 MB available, 0 MB held, 2048 MB kept free';
      SchedJob jobOf({String? short}) => _job(
        'J',
        pending: <SchedUnit>[macOnly],
        remoteAllowed: true,
        memMb: 7680,
        memShortWhy: <String, String>{if (short != null) 'mac': short},
      );
      final SchedJob job = jobOf();
      final SchedJob refused = jobOf(short: short);
      SchedNode mac({int? measured}) => _remote(
        'mac',
        platform: DistPlatform.macos,
        memBudgetMb: limit,
        measuredMb: measured == null
            ? const <String, int>{}
            : <String, int>{job.memKey: measured},
      );
      final List<SchedNode> resting = <SchedNode>[_local(), mac()];
      expect(schedPlace(_world(resting, <SchedJob>[refused])), isEmpty);
      final SchedOutlet o = schedUnitOutlet(refused, macOnly, resting);
      expect(o.never, isNull, reason: 'it may run once the machine has it');
      expect(o.stalled, contains('mac: short of memory: $short'));
      expect(
        schedWaits(
          _world(resting, <SchedJob>[refused]),
          'J',
        ).singleWhere((SchedNodeWait w) => w.node == 'mac').kind,
        SchedWaitKind.unavailable,
      );
      expect(schedRemoteCandidates(refused, resting), <String>{'mac'});
      // The rest over, the same node takes it.
      expect(
        schedPlace(
          _world(<SchedNode>[_local(), mac()], <SchedJob>[job]),
        ).single.node,
        'mac',
      );
      // Measured past the limit: the one structural "cannot", at once.
      final SchedOutlet never = schedUnitOutlet(job, macOnly, <SchedNode>[
        _local(),
        mac(measured: limit + 256),
      ]);
      expect(never.never, contains('mac: its limit $limit MB'));
      expect(never.noNode, isFalse);
    });

    test('never once the only possible node failed it (the 2026-11-30 '
        'stuck unit), and noNode tells that apart from nothing configured', () {
      final SchedOutlet failed = schedUnitOutlet(
        _job(
          'J',
          remoteAllowed: true,
          avoid: <String, Set<int>>{
            'linux': <int>{1},
          },
        ),
        linuxOnly,
        <SchedNode>[
          _local(),
          _remote('mac', platform: DistPlatform.macos),
          _remote('linux'),
        ],
      );
      expect(failed.never, contains('linux: avoided'));
      expect(failed.never, contains('local: platform windows'));
      expect(failed.noNode, isFalse);

      final SchedOutlet none = schedUnitOutlet(
        _job('J', remoteAllowed: true),
        linuxOnly,
        <SchedNode>[_local(), _remote('mac', platform: DistPlatform.macos)],
      );
      expect(none.never, isNotNull);
      expect(none.noNode, isTrue);
    });

    test('noNode only when the config has no node for the unit at all: a '
        'Linux node barred for this job (Flutter mismatch, no snapshot so '
        'remote not allowed, left out by --workers) is not "no node"', () {
      final List<SchedNode> withLinux = <SchedNode>[
        _local(),
        _remote('linux', flutterVersion: '3.49.0'),
      ];
      // Flutter 3.49.0 on the Linux node, the job pins 3.50.0.
      final SchedOutlet mismatch = schedUnitOutlet(
        _job('J', remoteAllowed: true),
        linuxOnly,
        withLinux,
      );
      expect(mismatch.never, contains('linux: Flutter 3.49.0'));
      expect(mismatch.noNode, isFalse);
      // The snapshot could not be made: remote not allowed.
      final SchedOutlet noSnapshot = schedUnitOutlet(
        _job('J'),
        linuxOnly,
        <SchedNode>[_local(), _remote('linux')],
      );
      expect(noSnapshot.never, contains('linux: remote not allowed'));
      expect(noSnapshot.noNode, isFalse);
      // --workers=local leaves the Linux node out.
      final SchedOutlet excluded = schedUnitOutlet(
        _job('J', remoteAllowed: true, nodes: <String>{kSchedLocalNode}),
        linuxOnly,
        <SchedNode>[_local(), _remote('linux')],
      );
      expect(excluded.never, contains('linux: not in job nodes'));
      expect(excluded.noNode, isFalse);
      expect(schedNoConfiguredNode(linuxOnly, <SchedNode>[_local()]), isTrue);
      expect(
        schedNoConfiguredNode(
          _u(2, 1000, capabilities: <String>{'golden'}),
          <SchedNode>[_local(), _remote('linux')],
        ),
        isTrue,
      );
    });

    test('stalled while every possible node is unhealthy, cannot prepare, '
        'or unavailable; open again when one is not', () {
      final SchedJob j = _job('J', remoteAllowed: true, prepareKey: 'k');
      expect(
        schedUnitOutlet(j, linuxOnly, <SchedNode>[
          _local(),
          _remote('a', healthy: false),
          _remote('b', cannotPrepare: <String>{'k'}),
          _remote('c', busySlots: <int>{0, 1}),
        ]).stalled,
        allOf(
          contains('a: unhealthy'),
          contains('b: cannot prepare k'),
          contains('c: every slot busy'),
        ),
      );
      expect(
        schedUnitOutlet(j, linuxOnly, <SchedNode>[_local(), _remote('c')]).open,
        isTrue,
      );
    });
  });

  group('scenarios: local 3 slots 40 GB + mac 2 + linux 2', () {
    const SchedWorldExtras extras = SchedWorldExtras(
      jobCommit: <String, String>{'T': 'c', 'T2': 'c'},
    );
    List<SchedNode> nodes() => <SchedNode>[
      _local(capabilities: <String>{'itest'}),
      _remote(
        'mac',
        platform: DistPlatform.macos,
        speed: 0.6,
        warm: <int, String>{0: 'c', 1: 'c'},
      ),
      _remote('linux', speed: 0.9, warm: <int, String>{0: 'c', 1: 'c'}),
    ];

    void expectSane(SchedWorld w, List<SchedPlacement> ps) {
      final Map<String, int> perNode = <String, int>{};
      int localMem = 0;
      for (final SchedPlacement p in ps) {
        if (!p.light) perNode[p.node] = (perNode[p.node] ?? 0) + 1;
        if (p.node == kSchedLocalNode) localMem += p.memMb;
      }
      for (final SchedNode n in w.nodes) {
        expect(perNode[n.name] ?? 0, lessThanOrEqualTo(n.slots));
      }
      expect(localMem, lessThanOrEqualTo(40000));
      final Map<String, Set<int>> seen = <String, Set<int>>{};
      for (final SchedPlacement p in ps) {
        final Set<int> s = seen.putIfAbsent(p.job, () => <int>{});
        for (final int id in p.units) {
          expect(s.add(id), isTrue, reason: 'unit $id of ${p.job} twice');
        }
      }
    }

    test('a remote-allowed test run fills the remote slots first', () {
      final SchedWorld w = _world(nodes(), <SchedJob>[
        _job('T', remoteAllowed: true, pending: _units(200, 5000), memMb: 4000),
      ]);
      final List<SchedPlacement> ps = schedPlace(w, extras: extras);
      expectSane(w, ps);
      expect(_nodesOf(ps.take(4).toList()), <String>{'mac', 'linux'});
      expect(ps.first.node, 'mac', reason: 'fastest first');
    });

    test('mixed submissions land where they belong', () {
      final SchedWorld w = _world(nodes(), <SchedJob>[
        _job(
          'An',
          kind: SchedJobKind.analyze,
          pending: <SchedUnit>[_u(1, 120000)],
          light: true,
          memMb: 8000,
        ),
        _job(
          'B',
          kind: SchedJobKind.build,
          submittedUs: 1,
          pending: <SchedUnit>[_u(1, 300000)],
          worktreeExclusive: 'wt1',
          memMb: 6000,
        ),
        _job(
          'I',
          kind: SchedJobKind.itest,
          submittedUs: 2,
          pending: <SchedUnit>[
            _u(1, 60000, capabilities: <String>{'itest'}),
            _u(2, 60000, capabilities: <String>{'itest'}),
          ],
          memMb: 3000,
        ),
        _job(
          'T',
          submittedUs: 3,
          remoteAllowed: true,
          pending: _units(60, 10000),
          memMb: 4000,
        ),
      ]);
      final List<SchedPlacement> ps = schedPlace(w, extras: extras);
      expectSane(w, ps);
      final SchedPlacement an = ps.firstWhere(
        (SchedPlacement p) => p.job == 'An',
      );
      expect(an.light, isTrue);
      expect(
        ps
            .where((SchedPlacement p) => p.job == 'I')
            .map((SchedPlacement p) => p.node)
            .toSet(),
        <String>{kSchedLocalNode},
      );
      expect(
        ps.where((SchedPlacement p) => p.job == 'I').length,
        2,
        reason: 'both itest files run side by side',
      );
      expect(
        ps.singleWhere((SchedPlacement p) => p.job == 'B').node,
        kSchedLocalNode,
      );
      final List<SchedPlacement> t = <SchedPlacement>[
        for (final SchedPlacement p in ps)
          if (p.job == 'T') p,
      ];
      expect(t.length, 4);
      expect(_nodesOf(t), <String>{'mac', 'linux'});
    });

    test('local busy, remotes idle: test batches go remote, none wait', () {
      final SchedWorld w = _world(
        nodes(),
        <SchedJob>[
          _job(
            'T2',
            remoteAllowed: true,
            pending: _units(40, 10000),
            memMb: 4000,
          ),
          _job('L', submittedUs: 1, pending: _units(5, 10000, from: 100)),
        ],
        running: <SchedRunning>[
          for (int i = 0; i < 3; i++)
            _run('b$i', 'X', kSchedLocalNode, i, estMs: 600000),
        ],
      );
      final List<SchedPlacement> ps = schedPlace(w, extras: extras);
      expect(ps.length, 4);
      expect(ps.every((SchedPlacement p) => p.job == 'T2'), isTrue);
      expect(_nodesOf(ps), <String>{'mac', 'linux'});
      // The local-only job waits for the earliest local slot.
      expect(schedEta(w, 'L', extras: extras), const Duration(minutes: 10));
    });
  });

  group('a test batch books by the batches of its size (BUG-5917)', () {
    test('size classes are powers of two', () {
      expect(<int>[1, 2, 3, 4, 5, 8, 9, 44].map(schedUnitsClass), <int>[
        1,
        2,
        4,
        4,
        8,
        8,
        16,
        64,
      ]);
    });

    test('a small batch is booked by small batches, not by the key\'s '
        'fattest ones', () {
      // self-mac's test key, shaped like its 14 days: small batches ~1-5 GB,
      // big ones up to 7.3 GB, so the key over every size books 7680 MB.
      final List<SchedPeakSample> samples = <SchedPeakSample>[
        for (int i = 0; i < 20; i++) (mb: 1200 + i * 200, units: 1 + i % 2),
        for (int i = 0; i < 20; i++) (mb: 5000 + i * 120, units: 40),
      ];
      final int all = heavyBookFromPeaks(<int>[
        for (final SchedPeakSample s in samples) s.mb,
      ])!;
      final int two = schedBatchMeasuredMb(samples, 2)!;
      expect(all, greaterThanOrEqualTo(7680));
      expect(
        two,
        heavyBookFromPeaks(<int>[for (int i = 0; i < 20; i++) 1200 + i * 200]),
      );
      expect(two, lessThan(6452), reason: '16 GB Mac: 8.5 GB less 2 GB kept');
      expect(
        schedBatchMeasuredMb(samples, 44),
        all,
        reason: 'a batch of the biggest class takes every size in',
      );
      expect(
        schedLeastMeasured(all, two),
        two,
        reason: 'the size class lowers the key\'s booking, never raises it',
      );
      expect(schedLeastMeasured(all, null), all);
      expect(schedLeastMeasured(null, two), two);
    });

    test('a node that refused a batch for memory gets at most what fits, the '
        'units only it may run first', () {
      final List<SchedUnit> pending = <SchedUnit>[
        for (int i = 1; i <= 30; i++) _u(i, 10000),
        for (int i = 31; i <= 33; i++)
          _u(i, 1000, platforms: <DistPlatform>{DistPlatform.macos}),
      ];
      List<int> cut(int? most) => schedPlace(
        _world(
          <SchedNode>[_remote('mac', platform: DistPlatform.macos, slots: 1)],
          <SchedJob>[
            _job(
              'J',
              remoteAllowed: true,
              localAllowed: false,
              pending: pending,
              memShortUnits: <String, int>{if (most != null) 'mac': most},
            ),
          ],
        ),
      ).single.units;
      expect(
        cut(null).length,
        greaterThan(5),
        reason: 'no refusal: the usual cut',
      );
      expect(cut(5).length, 5);
      expect(cut(5).take(3), <int>[31, 32, 33]);
      expect(cut(2), <int>[31, 32], reason: 'Mac-only first');
      expect(cut(1).length, 1);
      expect(schedHalfBatch(22), 11);
      expect(schedHalfBatch(1), 1);
    });

    test('a batch holds no more heavy suites than its ceiling there does, '
        'whatever its time budget lets in; the rest go in later batches '
        '(BUG-5993: five whole-repo AST guards in one batch passed self-mac\'s '
        '12 GB every time)', () {
      expect(schedMemHeavyMost(12288), 1);
      expect(
        schedMemHeavyMost(kDistTestBatchBaseMb + 3 * kDistMemHeavySuiteMb),
        3,
      );
      expect(schedMemHeavyMost(2048), 1, reason: 'always one');
      expect(schedMemHeavyNeedMb(0), 0);
      expect(
        schedMemHeavyNeedMb(2),
        kDistTestBatchBaseMb + 2 * kDistMemHeavySuiteMb,
      );
      // The worker's estimate is at least what the heavy suites take, and
      // never past the ceiling.
      expect(
        schedRemoteNeedMb(measuredMb: 3000, memMb: 2000, capMb: 12288),
        3000,
      );
      expect(
        schedRemoteNeedMb(
          measuredMb: 3000,
          memMb: 2000,
          capMb: 12288,
          heavyMb: schedMemHeavyNeedMb(1),
        ),
        schedMemHeavyNeedMb(1),
      );
      expect(
        schedRemoteNeedMb(
          measuredMb: null,
          memMb: 2000,
          capMb: 12288,
          heavyMb: schedMemHeavyNeedMb(3),
        ),
        12288,
      );

      SchedUnit heavy(int id) => SchedUnit(
        id: id,
        path: 'test/heavy${id}_test.dart',
        weightMs: 60000,
        memHeavy: true,
      );
      final List<SchedUnit> pending = <SchedUnit>[
        for (int i = 1; i <= 5; i++) heavy(i),
        ..._units(20, 10000, from: 101),
      ];
      List<int> cut({int? budget, int capMb = 12288}) => schedPlace(
        _world(
          <SchedNode>[_remote('mac', slots: 1, memBudgetMb: budget)],
          <SchedJob>[
            _job(
              'J',
              remoteAllowed: true,
              localAllowed: false,
              capMb: capMb,
              pending: pending,
            ),
          ],
        ),
      ).single.units;
      int heavyIn(List<int> ids) => ids.where((int id) => id <= 5).length;
      final List<int> first = cut();
      expect(heavyIn(first), 1, reason: '$first');
      expect(first.length, greaterThan(1), reason: 'light ones beside it');
      // A node whose budget is below the kind's ceiling holds its batch to
      // that budget.
      expect(heavyIn(cut(budget: 8192)), 1);
      // A ceiling with room for more takes more.
      expect(
        heavyIn(cut(capMb: kDistTestBatchBaseMb + 3 * kDistMemHeavySuiteMb)),
        3,
      );
      // Refused for memory: what fits, still under the heavy count.
      final List<int> refused = schedPlace(
        _world(
          <SchedNode>[_remote('mac', slots: 1)],
          <SchedJob>[
            _job(
              'J',
              remoteAllowed: true,
              localAllowed: false,
              pending: pending,
              memShortUnits: const <String, int>{'mac': 4},
            ),
          ],
        ),
      ).single.units;
      expect(refused.length, lessThanOrEqualTo(4));
      expect(heavyIn(refused), lessThanOrEqualTo(1));
      // The flag goes over the wire and back.
      expect(schedUnitFromJson(schedUnitToJson(heavy(1))).memHeavy, isTrue);
      expect(schedUnitToJson(_u(2, 1)).containsKey('memHeavy'), isFalse);
    });

    test('a memory refusal rests the node for the job it refused, not for '
        'every job: another job still goes there with its usual batch '
        '(BUG-5969: one fat job kept a 16 GB Mac off for every job all '
        'night)', () {
      const String short =
          'the machine has 11786 MB available, 0 MB of it held for other '
          'admitted work, and keeps 2048 MB free: short of the 13056 MB '
          'this batch is estimated to take';
      final SchedJob fat = _job(
        'fat',
        remoteAllowed: true,
        localAllowed: false,
        pending: _units(30, 10000),
        memShortWhy: <String, String>{'mac': short},
        memShortUnits: <String, int>{'mac': 1},
      );
      final SchedJob other = _job(
        'other',
        submittedUs: 1,
        remoteAllowed: true,
        localAllowed: false,
        pending: _units(30, 10000, from: 101),
      );
      final List<SchedNode> nodes = <SchedNode>[
        _remote('mac', platform: DistPlatform.macos, slots: 2),
      ];
      final SchedWorld world = _world(nodes, <SchedJob>[fat, other]);
      final List<SchedPlacement> placed = schedPlace(world);
      expect(placed.map((SchedPlacement p) => p.job).toSet(), <String>{
        'other',
      });
      expect(
        placed.first.units.length,
        greaterThan(1),
        reason: "the cut to what fits was the refused job's, not its own",
      );
      expect(
        schedWaits(
          world,
          'fat',
        ).singleWhere((SchedNodeWait w) => w.node == 'mac').kind,
        SchedWaitKind.unavailable,
      );
      expect(
        schedWaits(world, 'other').where((SchedNodeWait w) => w.node == 'mac'),
        isEmpty,
        reason: 'nothing keeps the other job off it',
      );
    });

    test(
      'a unit kept off only by other work on a healthy node is congested '
      '(the daemon waits kSchedCongestedFor); a node down, failing the '
      'prepare, or refusing with nothing else there is a stall (BUG-5969)',
      () {
        final SchedUnit macOnly = _u(
          1,
          1000,
          platforms: <DistPlatform>{DistPlatform.macos},
        );
        const String short = 'short of the 7168 MB this batch';
        SchedJob job({bool congested = false, bool refused = true}) => _job(
          'J',
          pending: <SchedUnit>[macOnly],
          remoteAllowed: true,
          prepareKey: 'k',
          memShortWhy: <String, String>{if (refused) 'mac': short},
          memShortCongested: <String>{if (refused && congested) 'mac'},
        );
        SchedNode mac({
          bool healthy = true,
          Set<int> busySlots = const <int>{},
          Set<String> cannotPrepare = const <String>{},
        }) => _remote(
          'mac',
          platform: DistPlatform.macos,
          healthy: healthy,
          busySlots: busySlots,
          cannotPrepare: cannotPrepare,
        );
        SchedOutlet outlet(SchedJob j, SchedNode n) =>
            schedUnitOutlet(j, macOnly, <SchedNode>[_local(), n]);

        final SchedOutlet held = outlet(job(congested: true), mac());
        expect(held.stalled, contains('short of memory'));
        expect(held.congested, isTrue, reason: 'other admitted work held it');
        final SchedOutlet idle = outlet(job(), mac());
        expect(idle.stalled, isNotNull);
        expect(idle.congested, isFalse, reason: 'no room even idle');
        final SchedOutlet slots = outlet(
          job(refused: false),
          mac(busySlots: <int>{0, 1}),
        );
        expect(slots.stalled, contains('every slot busy'));
        expect(slots.congested, isTrue);
        final SchedOutlet mixed = schedUnitOutlet(
          job(refused: false),
          macOnly,
          <SchedNode>[
            _local(),
            mac(busySlots: <int>{0, 1}),
            _remote('mac2', platform: DistPlatform.macos, healthy: false),
          ],
        );
        expect((mixed.congested, mixed.queues), (false, true));
        expect((slots.queues, idle.queues), (true, false));
        expect(
          outlet(job(congested: true), mac(healthy: false)).congested,
          isFalse,
        );
        expect(
          outlet(
            job(congested: true),
            mac(cannotPrepare: <String>{'k'}),
          ).congested,
          isFalse,
        );
      },
    );

    test('too few batches of the class: the next class with enough books it; '
        'sizes not recorded: none, and the key\'s measurement over every '
        'size stands', () {
      expect(
        schedBatchMeasuredMb(<SchedPeakSample>[
          for (int i = 0; i < 4; i++) (mb: 1000, units: 1),
          for (int i = 0; i < 20; i++) (mb: 7000, units: 40),
        ], 1),
        heavyBookFromPeaks(<int>[
          for (int i = 0; i < 4; i++) 1000,
          for (int i = 0; i < 20; i++) 7000,
        ]),
      );
      expect(
        schedBatchMeasuredMb(<SchedPeakSample>[
          for (int i = 0; i < 20; i++) (mb: 1000, units: null),
        ], 1),
        isNull,
      );
    });

    test('a smaller batch never books more than a bigger class does '
        '(self-mac: 1 suite\'s p95 above that of up to 2)', () {
      final List<SchedPeakSample> samples = <SchedPeakSample>[
        for (int i = 0; i < 20; i++) (mb: 3000 + i * 150, units: 1),
        for (int i = 0; i < 20; i++) (mb: 2000, units: 2),
      ];
      final int one = heavyBookFromPeaks(<int>[
        for (int i = 0; i < 20; i++) 3000 + i * 150,
      ])!;
      final int two = schedBatchMeasuredMb(samples, 2)!;
      expect(two, lessThan(one));
      expect(schedBatchMeasuredMb(samples, 1), two);
    });
  });
  group('node quarantine (BUG-5975)', () {
    SchedNode trialNode({bool trial = true}) => SchedNode(
      name: 'win',
      platform: DistPlatform.windows,
      capabilities: const <String>{},
      slots: 2,
      flutterVersion: _flutter,
      trialOnly: trial,
    );

    test('a node on trial gets one unit, not a batch cut for a working '
        'node', () {
      final SchedJob j = _job(
        'J',
        remoteAllowed: true,
        localAllowed: false,
        pending: _units(120, 10000),
      );
      final List<SchedPlacement> placed = schedPlace(
        _world(<SchedNode>[trialNode()], <SchedJob>[j]),
      );
      expect(placed.map((SchedPlacement p) => p.units.length), <int>[1, 1]);
    });

    test('a quarantined node (unhealthy) takes nothing; its units are '
        'stalled, not never placeable', () {
      final SchedJob j = _job(
        'J',
        remoteAllowed: true,
        localAllowed: false,
        pending: _units(3, 10000),
      );
      final List<SchedNode> nodes = <SchedNode>[_remote('win', healthy: false)];
      expect(schedPlace(_world(nodes, <SchedJob>[j])), isEmpty);
      final SchedOutlet o = schedUnitOutlet(j, j.pending.first, nodes);
      expect(o.never, isNull);
      expect(o.stalled, isNotNull);
    });

    test('a speculative copy (a whole batch) never goes to a node on '
        'trial', () {
      // An analyze: test batches never get copies (schedKindSpeculates).
      final SchedJob j = _job(
        'J',
        kind: SchedJobKind.analyze,
        remoteAllowed: true,
        localAllowed: false,
        running: 1,
        runningUnits: <SchedUnit>[_u(1, 6000000)],
      );
      SchedWorld w({required bool trial}) => _world(
        <SchedNode>[
          trialNode(trial: trial),
          _remote('lin', slots: 1, speed: 4.0),
        ],
        <SchedJob>[j],
        running: <SchedRunning>[
          _run(
            't1',
            'J',
            'lin',
            0,
            units: <int>[1],
            estMs: 24000000,
            startedUs: _now - 60 * 60 * _sec,
          ),
        ],
      );
      expect(
        schedPlace(
          w(trial: false),
        ).where((SchedPlacement p) => p.node == 'win' && p.duplicateOf != null),
        isNotEmpty,
        reason: 'a working node gets the copy',
      );
      expect(
        schedPlace(w(trial: true)).where((SchedPlacement p) => p.node == 'win'),
        isEmpty,
      );
    });
  });

  test('this machine books a job its client did not measure by what its '
      'memory key measured here, the client\'s number only without that '
      '(BUG-5976)', () {
    final SchedJob dist = _job(
      'D',
      pending: _units(4, 1000),
      memMb: 12288,
      memScope: 'dir',
    );
    final String key = schedMemKey(SchedJobKind.test, 'dir');
    final SchedNode measured = SchedNode(
      name: kSchedLocalNode,
      platform: DistPlatform.windows,
      capabilities: const <String>{},
      slots: 3,
      memBudgetMb: 48640,
      measuredMb: <String, int>{key: 8704},
    );
    expect(dist.memMbOn(_local(memBudgetMb: 48640)), 12288);
    expect(dist.memMbOn(measured), 8704);
    // A client's own measurement of runs here stands (heavy.dart).
    final SchedJob leased = _job(
      'L',
      pending: _units(1, 1000),
      memMb: 5000,
      memMeasured: true,
      memScope: 'dir',
    );
    expect(leased.memMbOn(measured), 5000);
  });

  // BUG-6031: self-mac's room was 9444 MB, the `test` key measured 9984 MB
  // over batches of every size; 3 Mac-only suites queued "remote memory:
  // self-mac 0/9444 MB booked, needs 9984 MB" for over an hour -- a wait
  // for memory nothing there held, so no stall clock ended it.
  group('a booking never outgrows an empty node (BUG-6031)', () {
    SchedNode mac({int? room, Map<String, int>? measured}) => _remote(
      'self-mac',
      platform: DistPlatform.macos,
      slots: 2,
      memBudgetMb: 13056,
      memRoomMb: room,
      measuredMb: measured ?? <String, int>{'test': 9984},
    );
    SchedJob macOnly() => _job(
      'G',
      pending: <SchedUnit>[
        for (int i = 1; i <= 3; i++)
          _u(i, 1000, platforms: <DistPlatform>{DistPlatform.macos}),
      ],
      localAllowed: false,
      remoteAllowed: true,
      capMb: 16384,
    );

    test('a measurement past the room books the room: the job starts on '
        'the idle node instead of waiting for memory', () {
      final SchedNode n = mac(room: 9444);
      expect(macOnly().memMbOn(n), 9984, reason: 'the limit judges this');
      expect(macOnly().bookMbOn(n), 9444);
      final SchedWorld w = _world(
        <SchedNode>[_local(), n],
        <SchedJob>[macOnly()],
      );
      expect(
        schedWaits(
          w,
          'G',
        ).where((SchedNodeWait x) => x.kind == SchedWaitKind.memory),
        isEmpty,
      );
      final List<SchedPlacement> ps = schedPlace(w);
      expect(ps, hasLength(1));
      expect(ps.single.node, 'self-mac');
      expect(ps.single.memMb, 9444);
    });

    test('a second batch then waits for the first to end (memory held by '
        'work that ends), not forever', () {
      final SchedNode n = mac(room: 9444);
      final SchedWorld w = _world(
        <SchedNode>[_local(), n],
        <SchedJob>[macOnly()],
        running: <SchedRunning>[
          _run('t1', 'G', 'self-mac', 0, memMb: 9444, estMs: 1000),
        ],
      );
      expect(schedPlace(w), isEmpty);
      final SchedNodeWait wait = schedWaits(
        w,
        'G',
      ).singleWhere((SchedNodeWait x) => x.node == 'self-mac');
      expect(wait.kind, SchedWaitKind.memory);
      expect(wait.why, contains('9444/9444 MB booked'));
    });

    test('no room known: the limit is the budget and a measurement past it '
        'cannot run there (handed back at once, not queued)', () {
      final SchedNode n = mac(measured: <String, int>{'test': 14080});
      expect(macOnly().bookMbOn(n), 14080);
      final SchedWorld w = _world(
        <SchedNode>[_local(), n],
        <SchedJob>[macOnly()],
      );
      final SchedNodeWait wait = schedWaits(
        w,
        'G',
      ).singleWhere((SchedNodeWait x) => x.node == 'self-mac');
      expect(wait.kind, SchedWaitKind.cannot);
      final SchedOutlet o = schedUnitOutlet(
        macOnly(),
        macOnly().pending.first,
        w.nodes,
      );
      expect(o.never, contains('its limit 13056 MB < the 14080 MB'));
    });

    test('for every node, measurement and room: a job the node is '
        'available to never waits for memory with nothing booked there', () {
      for (final int? room in <int?>[null, 1, 4000, 9444, 13056]) {
        for (final int m in <int>[1000, 9444, 9984, 13056, 20000]) {
          final SchedNode n = mac(
            room: room,
            measured: <String, int>{'test': m},
          );
          final SchedWorld w = _world(
            <SchedNode>[_local(), n],
            <SchedJob>[macOnly()],
          );
          for (final SchedNodeWait x in schedWaits(w, 'G')) {
            expect(
              x.kind,
              isNot(SchedWaitKind.memory),
              reason: 'room $room, measured $m: ${x.why}',
            );
          }
        }
      }
    });
  });
}

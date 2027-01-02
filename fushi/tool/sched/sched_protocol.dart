// The wire format between the scheduler's clients (sched_client.dart) and
// its daemon (sched_daemon.dart): JSON objects, one per line, over a
// loopback TCP connection whose port and token are in
// <state>/sched/endpoint.json (sched_launch.dart).
//
// Every message is an object with a type field `t`. The first line a client
// sends is `hello`; the daemon answers `welcome` (the connection is a
// session from then on) or `refuse` and closes. `hello` with purpose
// `retire` and a higher generation than the daemon's asks it to retire
// instead (that form never changes, so a newer client can always retire an
// older daemon whatever else changed).
//
// Compatibility: [kSchedProtocol] names the wire format, [kSchedGeneration]
// the behaviour. A daemon serves clients of its own protocol whose
// generation is not newer than its own and not older than
// [kSchedOldestClientGeneration]; a client that finds an older generation
// retires that daemon and starts its own. Support for an older client's
// form is dropped by raising that floor, never kept as a per-message
// legacy branch. A change an older peer could no longer parse needs a new
// [kSchedProtocol]. [kSchedGeneration] needs nobody: develop gives every change
// of the scheduler a number of its own after the merge.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../test_flow/dist_plan.dart'
    show DistHostExecutable, DistPlatform, kDistHostExecutables;
import '../test_flow/heavy_budget.dart' show HeavyCompile, HeavyKind;
import '../test_flow/sched_since_this.dart';
import 'sched_model.dart';
import 'sched_work.dart';

/// The wire format version.
const int kSchedProtocol = 1;

/// The behaviour version: the newer one of two daemons is the one to run.
/// Never written by hand: every change of the scheduler's code gets the next
/// number on develop after its merge (tool/sched_generation.dart), and until
/// then goes by the one it started from, as a private daemon of its checkout
/// (sched_launch.dart schedScope). What a peer has to know of something new
/// says kSchedSinceThis (test_flow/sched_since_this.dart). What changed with a
/// number is the history of sched_generation.json; up to 122 it is told here.
///
/// 2: prefetch only to nodes the policy may give the job, remote slot locks
/// recorded by the node (released when idle / at exit even when only a
/// prefetch took them).
///
/// 3: runs outside every checkout for real: worker_slot.sh bundled next to
/// the kernel and loaded at start (--resources), relative paths refused
/// (wire fields, workers config, state dir).
///
/// 4: one judgment of a unit's way out (sched_policy.dart schedUnitOutlet)
/// asked for every pending unit every round: never placeable -> handed back
/// at once, stalled (unhealthy / cannot prepare / every slot busy elsewhere)
/// -> handed back after kSchedStalledFor; a second unreachable / prepare
/// failure of a unit on a node avoids that node.
///
/// 5: a connection whose write fails (peer reset) ends like a read error
/// instead of raising an uncaught error.
///
/// 6: host executables (node, ffmpeg, python, headless Chrome) are node
/// capabilities only by probe (sched_exes.dart: this machine at start,
/// worker_slot.sh `exes` remotely), never by the workers config; tasks.jsonl
/// journals `outcome` (sched_stats.dart SchedTaskOutcome: busy apart from
/// infra), `nodeSlots`, and `queuedUs` from when the batch's units last
/// entered the queue.
///
/// 7: `unplaceable.noNode` only when the config has no node for the unit at
/// all (schedNoConfiguredNode); speculation and hold-back see a straggler
/// far past its estimate as needing that long again (schedExpectedEndUs)
/// and node speed is corrected by the batches running there
/// (schedLiveSpeed); worktree-exclusive runs compare checkouts as
/// SchedWorktree (one spelling: heavyWorktreeKey); this machine's capacity
/// comes from one node view, foreign light lanes included, and a local slot
/// is taken against what older tools hold at that moment; remote nodes are
/// closed (every lock, held or being taken, let go) on reload and exit, and
/// a kill that comes before a batch's process starts is kept.
///
/// 8: the process a local grant goes to holds its grant file
/// (`granted.hold` / `runLocal.hold`, SchedGrantHold): a daemon that dies
/// leaves its running grants visible to the next one as held, which counts
/// them against slots and budget until their holders let go; grant files
/// are scanned with the transition layer off too.
///
/// 9: a remote slot that answered busy is a node fact
/// (SchedNode.busySlots, taken with no expected end), no longer a running
/// task ending when the backoff does: hold-back, the earliest finish,
/// speculation and the ETA wait only for this scheduler's own tasks; the
/// busy backoff doubles for each busy answer in a row (up to 8x).
///
/// 10: only analyze / compile-check jobs get speculative copies
/// (schedKindSpeculates), and a copy that came to no verdict (`localDone`
/// `infra`) never stops the other; the memory-reservation clock starts at
/// the first memory block and runs until a batch starts
/// (schedBlockedSince); each daemon holds `grant-<tag>.alive` for its life,
/// and an untaken grant of a live issuer counts as held (the issuer drops
/// it when its task ends) -- no longer covered only by the transition
/// layer; the prepare key comes from the snapshot's own worker_prepare.sh.
///
/// 11: a remote batch announced with `remoteStarted` that ends without a
/// verdict (infrastructure failure, busy at run time, killed) is announced
/// as `remoteLost`, so a client never waits for a batch that is over (a
/// single job whose remote copy failed waited for it forever); a daemon
/// takes its `.alive` lock under admission.lock, where the scan that
/// deletes unheld `.alive` files runs.
///
/// 12: an analyze job is the analyzer as typed (`flutter analyze` or `dart
/// analyze`) run from its package directory (fushi/ or packages/<name>/)
/// over checkout-relative paths in any dist package (SchedAnalyzeWork
/// tool / dir; worker_analyze.sh reads `<tool> <dir>` and then the paths on
/// stdin). (A generation-11 client's analyze went out in its old form
/// until generation 32.)
///
/// 13: remote nodes have a memory budget (defaultHeavyBudgetMb of the RAM
/// their probe reports as `mem_total_mb`) and a remote task books its job's
/// memory against it, as a local one does; before, remote tasks booked 0 MB
/// and self-linux (16 GB, no swap, 2 slots) OOM-killed the analysis server
/// of a full analyze that ran next to a test batch (exit 247).
///
/// 14: an analyze on another machine books by that machine's OS
/// (schedAnalyzeBookMbOn), not the number its client measured here.
///
/// 15: remote workers report the peak memory of their work's process group
/// and end it past DIST_MEM_CAP_MB; a remote batch books the p90 of what its
/// kind measured on that node (else the kind's ceiling) instead of a table
/// per OS; a prepare the machine itself refuses (untrusted mount point)
/// leaves the node unhealthy for hours.
///
/// 16: a kind not yet measured on a remote node books its ceiling held to
/// the node's budget (schedUnmeasuredBookMb), so a slot someone else holds
/// no longer keeps every batch of it off the node.
///
/// 17: 16 withdrawn -- an unmeasured kind books its ceiling again (beside a
/// slot someone else holds an analyze held to the budget is the OOM 13
/// fixed); this number only retires a running 16.
///
/// 18: remote workers on trusted Linux / macOS admit each batch by the
/// machine's available memory (DIST_MEM_NEED_MB / DIST_MEM_FLOOR_MB, a
/// reservation per admitted batch); there a slot someone else holds no
/// longer ends a node's idleness, and a refusal rests the node
/// (SchedRemoteFailureKind.memory).
///
/// 19: the admission by memory counts only for a job whose snapshot's
/// worker_proc.sh admits (SchedJob.workerAdmitsMemory, read from the
/// snapshot): an older snapshot keeps the older rule beside a slot someone
/// else holds. Worker scripts wait for their children through wp_wait.
///
/// 20: budgets are 3/4 of the RAM (was 5/8; a worker's `memBudgetShare`
/// sets its own, DistWorkerConfig) and a node's budget is its
/// limit: a job one batch of which books more there cannot run on it -- it
/// is not queued for it nor counted in its ETA, and its queued line names
/// the limit (schedWaits, the policy's own judgment, replaces the daemon's
/// copy); the idle-node exception and the per-snapshot admission flag
/// (SchedJob.workerAdmitsMemory, SchedNode.checksMemory) are gone, a remote
/// batch's ceiling is the node's budget, and a red remote batch during
/// which the kernel's OOM killer struck (worker_proc.sh WP_OOM_KILL) is a
/// memory failure of the node, not a verdict.
///
/// 23 (21 and 22 went to unmerged branches): feasibility by what a job is measured to need (sched_model.dart
/// schedBookMbOn): unmeasured, a job books the kind's ceiling held to the
/// node's budget and may try the node alone, so only a measurement past the
/// budget -- p95 + 10% of its peaks, or one batch ended at the node's
/// ceiling -- keeps it off (generation 20 judged unmeasured analyzes and builds by
/// the 16 GB ceiling and so could never place or measure them remotely);
/// this machine likewise, a client saying whether its booking is a
/// measurement (`bookMeasured` / `localBookMeasured`). Memory is measured
/// and booked per memory key (kind + analyze scope, SchedJob.memKey;
/// journal `memKey`, `overCapMb`), so the parts of a split analyze are not
/// booked as the whole run. A remote work ended by a SIGKILL from outside
/// its worker (worker_proc.sh WP_KILLED: OOM killer, jetsam) is a memory
/// failure on every platform; the machine-wide OOM counter only for a red
/// that is not the command's 1. One budget rule (schedBudgetFits) for the
/// policy and the daemon's last local check.
/// Also from 23: only the released scheduler (its generation and
/// behaviour hash as origin/develop's sched_generation.json records) runs
/// as the machine's shared daemon; any other checkout gets a private one
/// (sched_launch.dart schedScope), so an unmerged branch never takes the
/// shared daemon over and branches no longer race for generation numbers.
/// Also from 23: a memory key not measured on a node books its prior there,
/// the first enclosing key measured (schedMemKeyChain: a part of a split
/// analyze, its package, the kind); measured keys book p95 + 10% like this
/// machine (heavy_history heavyBookFromPeaks); a key ended at the kind's
/// ceiling is held to the node's whole limit next time (schedRemoteCapMb).
/// Also from 23: what remote nodes measured is the machine's, shared by
/// every daemon on it (sched_peaks.dart: <heavyDir>/remote_peaks.jsonl), so
/// a private daemon books by what the shared one learned; a batch ended at
/// a node's ceiling holds its key there only when the key's batches are of
/// one shape (schedMemKeyFixedShape: an analyze scope, a build -- not a
/// test, whose key carries its batch shape, heavy_budget testMemScope); and
/// `placeable` asks which other machines could run some works at all
/// (sched_policy.dart schedRemoteCandidates), answered once every remote
/// node has been probed (or [kSchedPlaceableProbeWait] passed): a whole-app
/// analyze is split into parts only when one of them may leave this
/// machine (heavy.dart _analyzeParts).
///
/// 24: the daemon reads develop's worker-files version and asks a shim
/// worker whose owner allows it (AUTO_UPDATE=1) and that is behind to
/// update its installed scripts (sched_worker_scripts.dart); --status
/// shows each shim worker's version, whether it is behind and whether
/// auto-update is on; only to a node it holds no slot of and runs nothing
/// on, and develop is read only while some node is a shim worker.
///
/// 25: a prepare's errno 448 on a path under .dart_tool/fushi_patched is
/// that snapshot's failure (a pre-BUG-5805 patched_pub.dart made junctions
/// there), no longer a machine failure that takes the node out for hours.
///
/// 26: a trusted worker runs develop's worker files, installed by the
/// daemon under their version (sched_remote_ssh.dart
/// schedTrustedInstallScript), a shim worker its installed copies; never a
/// snapshot's own. A node whose worker_prepare.sh lacks something
/// (`prepare_missing`) or that has no worker files yet gets no work; a
/// remote node's limit is held to its RAM less what it keeps free
/// (schedRemoteLimitMb), so a batch its worker turns down for memory is a
/// rest of the node, never a "cannot"; a suite no node can ever run ends
/// at once (`DIST TEST VERDICT: NOT RUN`, exit 72), one no node was
/// available for during kSchedStalledFor ends with exit 75 (`unplaceable`
/// carries `stalled`). A trusted take pins its worker-files version in
/// the slot's lock and an install keeps every pinned version; a machine
/// whose steps cannot start (no perl) says so in its log and --status, and
/// its remotes are not reported unreachable.
///
/// 27: a suite's placement reads `Platform.operatingSystem != 'x'` outside
/// a test's gate like `!Platform.isX`: it pins to the platform compared
/// with, as `==` does (dist_plan.dart scanSuiteRequirement).
///
/// 28: a daemon made with neither injected remotes nor loaded resources is
/// refused when it is made again (#4821 had deferred it to the first
/// remote use), and a relative state directory before anything is read
/// under it; a Windows step's pipes copy through package:fushi_ffi_view's
/// out-of-line views (sched_daemon.dart, step_processes_windows.dart).
///
/// 29: a remote slot is this machine's, not one scheduler's: its tenure,
/// lock state, pushed and prepared commits live in
/// <heavyDir>/remote-slots/ (sched_remote_claims.dart), and a scheduler
/// claims the slot (an OS lock) only from a batch's take to its end, a
/// prefetch only for its push. Another scheduler here uses the slot under
/// the same lock the moment the claim is let go; a slot claimed by one is
/// placed around (SchedNode.busySlots) without a backoff, and a claim lost
/// to a race is `taken`, never `busy`. A lock found lost is taken again
/// under the same tenure. 2026-12-04: the shared daemon met slots held by
/// this machine's private daemons busy 471 times.
///
/// 30: an inherited-stdio step of a process without a console (a detached
/// daemon) gets CREATE_NO_WINDOW instead of a visible console window, and
/// the WMI-started daemon's own console window is hidden (SW_HIDE) rather
/// than a focus-taking Windows Terminal window (step_processes_windows.dart,
/// sched_launch.dart schedSpawnViaWmi).
///
/// 31: a remote slot's lock is taken with consent to hand it over between
/// batches (worker_slot.sh `take ... handover`): another machine's
/// scheduler gets it once nobody worked on the checkout for HOLDER_GRACE
/// seconds, instead of being turned away busy until the owner's idle
/// release or the 15-minute stale takeover. Every step is checked against
/// the tenure (trusted: the owner check; shim: `as <tenure> <verb>`), and
/// a batch that finds its lock gone never started (busy, no fault of its
/// units). Leftovers that cannot be ended are `leftovers` (the slot rests).
/// The slot records moved to <heavyDir>/remote-slots-2/ so daemons of
/// generation 30 and older, which send plain shim steps, never share a
/// tenure with them. (BUG-5831, 2026-12-04.)
///
/// 32: a client older than [kSchedOldestClientGeneration] is refused at
/// hello, saying to merge develop, instead of being served through a legacy
/// branch of the message it sends: the generation-11 analyze form
/// (SchedAnalyzeWork.legacy, BUG-5737) is gone, and so is its
/// `legacyAnalyzeFrom` field in tasks.jsonl. A slot file an older tool
/// holds is journaled once per holder in <heavyDir>/sched-transition.jsonl
/// (kSchedTransitionJournal): the transition layer's clean-up condition
/// (BUG-5648) reads 7 days of it, which daemon.log does not keep.
///
/// 33: local batches run on the checkout's Flutter SDK entry
/// (fushi/tool/flutter_sdk_store.dart, recorded in
/// .dart_tool/fushi_flutter_root): the installed SDK is no longer patched in
/// place, so an older daemon would build on an unpatched framework. A
/// checkout that has the store but no entry yet is refused instead.
///
/// 34: the node probe also measures dbus-daemon / xdg-dbus-proxy
/// (kDistHostExecutables in tool/test_flow/dist_plan.dart), and a suite that
/// launches them asks for them, so an older daemon would place it on a node
/// without them.
///
/// 35: a `Platform.isX` check that names every worker platform (windows,
/// macos, linux) joined by `||` -- the same value on every node -- no longer
/// pins its suite (dist_plan.dart `_platformInvariantChecks`, BUG-5917), so
/// an older daemon would still hold such a suite for a macOS node.
/// And a remote test batch's need (DIST_MEM_NEED_MB) is what batches of its
/// size took on that node (sched_model.dart schedBatchMeasuredMb, sizes in
/// <heavyDir>/remote_peaks_v2.jsonl), so an older daemon would still send a
/// 2-suite batch at its key's fattest batches' 7680 MB.
/// A node whose worker refused a batch for memory gets, at once, the most
/// units whose need fits the room the worker reported, units only some
/// nodes may run first (sched_daemon.dart _unitsThatFit, sched_policy.dart
/// _cut, SchedJob.memShortUnits); it rests only when not one unit fits:
/// an older daemon would rest it and offer the same fat batch until the
/// Mac-only suites in it stalled out.
///
/// 36: a memory refusal rests the node only for the job whose batch was
/// refused (sched_daemon.dart _Job.memShort, SchedJob.memShortWhy /
/// memShortUnits), kept by the daemon that sent it instead of in the node's
/// record every scheduler of this machine shares (BUG-5969): an older
/// daemon would rest the node for every job of every scheduler after one
/// job's fat batch was refused, and cut every job's batch to that job's fit.
/// A unit kept off only by other work on healthy nodes (their slots held by
/// other runs, or a memory refusal while other work held the memory) is
/// congested, waited out for kSchedCongestedFor (60 min) instead of being
/// handed back after kSchedStalledFor: an older daemon would end Mac-only
/// suites NOT RUN after 10 minutes of other gates' batches on the Mac.
///
/// 37: a remote batch is judged by the exit line its worker script writes
/// last on stdout (sched_worker_config.dart DistExitLine, distRemoteEnd;
/// BUG-5974) under a nonce the daemon sends each step (`DIST_EXIT_NONCE`,
/// a shim's `exit-line <nonce>` when its hello says `exit_line=yes`): only
/// that exact line, as the last one, counts. With it, its code is the
/// verdict (the work's own 255 is red); without it, ssh's 255 is a lost
/// connection and a negative code a remote process ended abnormally (a
/// signal), both infra -- for every ssh step, the control steps included.
/// An older daemon took every 255 for a lost connection and passed a -1 on
/// as the tests' exit code. Each batch's ssh runs with `-E <file> -o LogLevel=DEBUG1`; a batch
/// that does not end clean keeps its ssh log, stdout and stderr under
/// <heavyStateDir>/dist-batch-logs (sched_batch_logs.dart, bounded), named
/// in daemon.log; a batch whose temp directory was gone at its end says so
/// to the job (SchedRemoteResult.tmpGone, BUG-5973). A batch whose stdout
/// is still open kSchedOutputDrain after its ssh exited is infra (cut on
/// the way, BUG-5983), and a trusted worker's `"scratchDir"` goes to its
/// batches as DIST_SCRATCH_DIR (BUG-5982).
///
/// 38: a node whose batches keep ending in infra failures (3 in a row from
/// 2 jobs, any kind) is quarantined in the machine's record until a
/// single-unit trial batch comes to a verdict (sched_remote_nodes.dart
/// SchedRemoteNodeState.noteInfra, BUG-5975); the old machine failure is
/// its immediate trigger. An older daemon ignores the quarantine and keeps
/// sending a failing node whole batches (wight-win: 205 of 207 infra).
/// This machine's dist_test batches book what batches of their memory key
/// measured here, not the test ceiling (BUG-5976): an older daemon books
/// 12 GB for each and leaves this machine's slots idle behind its budget.
/// A remote step whose far end was not seen to end (ssh 255 without the
/// exit line, a signal, a kill the far end did not confirm) leaves its slot
/// unsettled on the machine's record (SchedRemoteSlotRecord.unsettled), and
/// whichever scheduler here takes it next reclaims it -- ends what is left
/// there -- before any batch (BUG-5980): an older daemon let the next batch
/// start beside the last one under the same tenure.
///
/// 40 (two branches each took 39 with different behaviour; neither 39
/// reached develop, so the union is 40): other machines take work only
/// from the machine's shared daemon. A private daemon (`serve --private`) gives no job another machine
/// (SchedDaemon.drivesRemotes); its checkout's clients hand every job that
/// may go elsewhere to the shared daemon over the delegate wire
/// ([kSchedDelegatePurpose]), which the shared daemon serves whatever the
/// client's generation, so those jobs queue in the one fair order with
/// everyone else's (decision infra-sched-private-daemon-fairness: a private
/// daemon's full dist_test held a 12 GB slot of self-linux outside it). An
/// older shared daemon refuses delegation (the client then keeps the job
/// here); an older private daemon still drives other machines. And a
/// trusted node's probe reports what its admission could grant with no
/// fushi work there (`mem_idle_mb`, worker_proc.sh wp_mem_idle_mb): its
/// room (sched_model.dart schedRemoteRoomMb), to which estimates, batch
/// sizes and the node's budget are held (decision
/// infra-sched-remote-limit-vs-admission: an unmeasured analyze asked
/// self-mac for its 13056 MB limit against 11.5 GB available idle and was
/// refused every time). An older daemon asks for the limit.
///
/// Also in 40: how a remote work ended is its exit line's alone
/// (BUG-5993): the worker writes `over-cap=<cap>/<seen>` (its sampler ended it past its
/// ceiling) and `oom-kill=<n>` into that line (sched_worker_config.dart
/// DistExitStatus), a SIGKILL from outside is read from the code, and the
/// stderr lines `over-cap` / `oom-kill` / `killed` are gone; a step sent a
/// nonce whose work ran (ssh 0, or output on stdout) and brought no exit
/// line is infra (DistRemoteNoExitLine). An older daemon read the sampler's
/// end from a stderr line that self-mac's long batches lost, and took
/// `flutter test`'s 0 after the sampler's TERM for a verdict: 100+ suites
/// went down as red. Test units carry `memHeavy` (dist_plan.dart
/// kDistMemHeavyTag): a batch holds no more of them than its ceiling
/// (sched_model.dart schedMemHeavyMost) and its worker's estimate is at
/// least what they take (schedMemHeavyNeedMb); an older daemon cut batches
/// by time alone and put five whole-repo AST guards in one.
///
/// 41: a test batch that failed without one test event ran no test and is
/// no verdict on its units (BUG-6029): they go elsewhere. With a line that
/// says the machine refuses it (distNodeRefusalLine: a file of the checkout
/// held by a process outside the batch, access denied) the node is
/// quarantined at once (SchedRemoteFailureKind.machine); otherwise two in a
/// row since a verdict quarantine it (SchedRemoteFailureKind.noEvents,
/// kSchedNoEventsQuarantineAfter). An older daemon took such a batch's exit
/// 1 for a verdict: wight-win, its sqlite3.dll held by a stray process,
/// ended every batch in 40 s and 1017 suites went down as new reds that
/// never started.
///
/// 42: a test batch whose runner exited non-zero before the harness
/// reported a result (no done event) with no test error in it is no
/// verdict either (DistBatchResult.runAborted, BUG-6030): the dist job
/// re-runs it once on another node like a timed-out batch. An older
/// daemon took it for a verdict: local `flutter test` dying with exit 255
/// and an empty stderr mid-batch put every suite it had not started down
/// as a new red that never started (111 in one gate run).
///
/// 43: what a batch books against a remote node's budget is held to the
/// node's room (SchedJob.bookMbOn, schedRoomBookMb, BUG-6031), so a job the
/// node is available to always fits there with nothing else booked; the
/// limit still judges the unheld measurement. An older daemon booked a
/// measurement past the room as is: 3 Mac-only suites queued "self-mac
/// 0/9444 MB booked, needs 9984 MB" for over an hour, a memory wait no
/// stall clock bounds.
///
/// 44 (this branch took 39 before develop reached 43; its behaviour
/// lands as 44): a job has a priority class (`submit` field `priority`,
/// sched_model.dart SchedPriority; absent: `normal`). Placement serves
/// every `gate` job (the merge gate's dist_test runs, local_gate.dart)
/// before any `normal` one, and a gate job reserves this machine's memory
/// as soon as memory is what keeps it off here (sched_policy.dart): an
/// older daemon would queue the gate behind ordinary dev-session jobs
/// (2026-12-09: 80 min wall for 33 min of batches). Older clients' submits
/// still parse (no field: normal), so the oldest client served is
/// unchanged. The class rides the delegate wire too (`submit` field
/// `priority`, kSchedDelegateProtocol 2), so a gate job a private
/// daemon's client hands the shared daemon keeps its class there.
///
/// 45: the shared daemon claims open pull requests for the local merge
/// gate by itself (sched_auto_gate.dart; workers config `"autoGate"`): it
/// lists them with gh, starts `tool/local_gate.dart --pr=N` for each head
/// that qualifies -- never a fork's -- and, while that is on, does not exit
/// when idle. No message or field changed; an older shared daemon simply
/// claims nothing, which is why it must be replaced for the switch to do
/// anything.
///
/// 46: every choice between slots (the best slot, hold back, where a
/// speculative copy goes) is by one cost, the estimated run x the node's
/// price (sched_model.dart SchedNode.timePrice: a regular remote 1, a
/// standby remote -- workers.local.json `standby` -- kSchedStandbyTimePrice,
/// this machine kSchedLocalTimePrice), so remotes are preferred and this
/// machine takes what may go elsewhere only when it is faster by more than
/// its price; a free slot is given up for a busy node only when that ends
/// the job sooner at no higher cost. An older daemon compared finish times
/// alone, this machine last only on a tie. Wire unchanged. (#5216 was
/// written as 45; #5208 took 45 first, so this is 46. #5182 took 45
/// with strict tiers and a per-node statistic that kept new analyze path
/// sets off a node whose measured ones mostly met its limit, BUG-6154;
/// neither reached develop: the tiers became prices, decision pr5182b, and
/// the statistic went with its cause, BUG-6161, decision pr5182a.)
///
/// 47: an automatic gate run starts from the environment the daemon was
/// started with (SchedDaemon.launchEnv), not its own with FUSHI_HEAVY_DIR,
/// so a gated PR's unreleased scheduler gets a private daemon; a daemon
/// that retires starts no more automatic runs but lets its own finish and
/// exits after them; only a whole run judged by this gate code counts as
/// a head's conclusion (test_flow/local_gate_conclusion.dart); a run's
/// output goes to a capped log. Wire unchanged. (#5208's follow-up, after
/// 46 reached develop.)
///
/// 48: remote test placement ignores startup-dominated samples and packs
/// short tails exclusive to one remote slot. Wire unchanged.
///
/// 49: keep Restart Manager checks on the local Windows desktop or
/// an explicitly capable remote. No change to the wire.
///
/// 50: a remote prepare failure (and a prepare success) is attributed to
/// the snapshot's whole tree (SchedJobSource.prepareKey `tree:<tree>`, so
/// native sources and generated inputs count), not to the pub-input hash,
/// which now only keys the worker's dependency warm-up. A failed tree stays
/// off the node without its fix or another tree being penalized or
/// credited. Older daemons share the node records; the `tree:` prefix keeps
/// their pub hashes apart. Wire unchanged. (The 12-16 integration recorded
/// this as a hash-only change while develop took 48 and 49.)
///
/// 51: Linux local batches now use process-group CPU samples to distinguish
/// stalled suite loads from slow compiles. Lost samples restart the idle
/// window. Heavy singleton refusals retain a separate limit for ordinary
/// batches. The message table and delegate wire are unchanged.
/// Unmeasured file-only analyzes allow for small idle memory fluctuations.
/// Also enables optional idle assistance for queued hosted shards or their host library prerequisite.
///
/// 52: dist_assist sessions yield to foreground work between probe-sized
/// batches. No field changes. Delegated sessions keep normal priority.
///
/// 53: a mixed batch below one heavy suite's memory floor backs off
/// without reducing the ordinary budget one suite at a time. Same wire.
///
/// 54: isolate heavy probes only in their own batch, leaving ordinary
/// work bounded by its own memory and time budget. Wire unchanged.
///
/// 55: dedicatedMemory per remote worker, consistent OS reserve when
/// placing jobs and admitting them on the worker. No wire field changes.
///
/// 56: a local step's pipes no longer depend on the thread that issued the
/// read (step_processes_windows.dart, BUG-6376): an older daemon loses the
/// output of a batch that was silent for minutes. Wire unchanged.
///
/// 57: Claude cloud machines as nodes (sched_remote_cloud.dart, only with a
/// cloud.local.json beside the workers config), for clients whose hello
/// purpose ends with kSchedCloudPurposeSuffix. Wire unchanged.
///
/// 58: a unit run in a hosted shard's place may go to them too (hello
/// purpose `dist_assist +cloud`), and what they can run leaves this machine
/// alone. Wire unchanged.
///
/// 59: a changed workers config takes effect node by node instead of once no
/// remote task runs (BUG-6427). Wire unchanged.
///
/// 60: an analyze of the whole app leaves this machine to the cloud machines
/// too, and long work waits a few minutes for one that was asked for instead
/// of starting here. Cloud machines take GitHub's queued shards of drafts too,
/// and of more than one pull request at once. Wire unchanged.
///
/// 61: a snapshot goes to a cloud machine as what differs from one the
/// mailbox has, not whole every time (BUG-6439). Wire unchanged.
///
/// 62: the `exes` probe starts the sweep of a worker's unused caches
/// (worker_cache.sh, BUG-6402), and a probed Chrome leaves no copy of
/// itself on macOS. Wire unchanged.
///
/// 63: a scheduler that only just started looks for a cloud machine before it
/// says there is none, and that there is none counts against neither the node
/// nor the units. A batch the OOM killer ended says what its memory key needs
/// at least, and the cloud machines go by each other's peaks. None of them
/// takes an analyze of the whole app at once; its directories go there as it
/// did. Wire unchanged.
///
/// 64: never released; its change is 66.
///
/// 65: a test batch is at least so long that its node's own overhead, now
/// measured, is no more than a quarter of it, unless all pending work is done
/// sooner (BUG-6447); a cloud machine leaves a native library for the others
/// as soon as it is built, by its toolchain (BUG-6448). Wire unchanged.
///
/// 66: how many units a job's batches take on a node whose worker refused
/// one for memory follows the room the worker measures at every admission
/// (BUG-6441), not only the end of this scheduler's own work there. Wire
/// unchanged.
///
/// 67: getting a slot ready is estimated by what it took there (journal
/// `prepareMs`, `fresh`), and a cold slot is left alone when the slots running
/// the job are done with it sooner (BUG-6450). A cloud machine is asked for
/// while the work that waits keeps it busy longer than it takes to come and
/// get ready (BUG-6451). Wire unchanged.
///
/// 68: a cloud machine is told of work on its way to it, says when it would
/// leave, and leaves only if its inbox still is what it read (BUG-6491).
/// Native work (cargo, cmake, ctest) is a kind of its own, which starts here
/// at once and is booked; a whole suite of it goes to a cloud machine that is
/// free now (`placeable` says so at once, BUG-6493). Message fields unchanged.
///
/// 69: a node says what its session may do, too -- follow a junction it
/// makes, DPAPI, WMI, `python3` by that name (dist_plan.dart
/// kDistHostExecutables `since`) -- and a suite that needs one goes only
/// where it was found; a red batch whose every error is the system refusing
/// such a thing is moved once and its node taken to lack it
/// (SchedRemoteFailureKind.lacks, BUG-6497). An older daemon knows no such
/// capability: [schedUnitsKnownTo] does not ask it for them. Message fields
/// unchanged.
///
/// 70: a private checkout's jobs reach the cloud machines: its delegate hello
/// says whether they may ([kSchedDelegatePurpose] with
/// kSchedCloudPurposeSuffix, BUG-6499). Before, a branch that changes the
/// scheduler had its whole merge gate queue on the owner's machines while
/// every cloud machine was off and none was asked for. A daemon that does not
/// know the word gets the old hello. Message fields unchanged.
///
/// 71: Codex cloud machines (codex-N) as nodes of their own provider
/// (sched_model.dart SchedCloudProvider, only with a codex.local.json beside
/// the workers config): their own mailbox, woken by the Codex CLI, and only
/// for clients whose hello purpose names them; +cloud alone still means
/// Claude's. A private checkout's delegate hello names them the same way, and
/// falls back to what an older daemon knows. Work waits only for a cloud
/// machine that was asked for: the first of each provider counted as coming
/// unasked, but only the first of all is asked for with any work. And Codex's
/// are the reserve of Claude's (sched_cloud_standing.dart): asked for, given
/// work and counted on only while none of Claude's is there or comes when
/// asked. A node is timed only by batches whose weights are measured
/// (sched_work.dart schedSpeedWeightMs), a package's tests weigh what the
/// app's do on average and say it is a guess (`guessed` of a unit, sent only
/// when true), and only slots that can really be used at once count: those
/// the node's memory has room for, and one here per worktree (BUG-6502). How
/// often a cloud provider that is out is tried is counted per provider
/// (schedCloudProbeDue), and `owner` in asked-N.json says that only a changed
/// config helps. Message fields unchanged.
///
/// 72: a suite is no longer pinned to Windows by a check that only spells how
/// the host names a program or that does nothing on its platform, and one that
/// compiles Java goes where `jdk` is (BUG-6863). Message fields unchanged.
///
/// 73: the small jobs of somebody writing code go before the merge gate's,
/// within a share of the slots' time (sched_quick.dart). The scheduler tells
/// them by their estimates; message fields unchanged.
///
/// 74: a dist job runs a red suite again on other
/// machines, one at a time, until it is red once more or shown to be its
/// machine's own (dist_node_fault.dart, BUG-6868). All on the client's side;
/// message fields unchanged.
///
/// 75: a test job may run several batches of one worktree here at once: one
/// in the worktree, the others each in a checkout of its own
/// (sched_local_checkouts.dart), for what no other machine can take now
/// (SchedJob.localCopies). Such a job asks for no `worktreeExclusive`; it
/// does ask an older scheduler, which would spread to this machine what the
/// others can do ([kSchedLocalCopiesGeneration]). Message fields unchanged.
///
/// 76: a node is kept off the suites it was alone in
/// getting wrong, and off every suite that starts processes while it gets those
/// wrong again and again (sched_node_wary.dart, BUG-6864), as long as another
/// node may take them. By the ledger the dist jobs write
/// (dist_fault_ledger.dart) and a unit's `spawns`, sent only when true: an
/// older daemon goes on sending them there. Message fields unchanged.
///
/// 77: a remote slot has its units only once it is ready (BUG-6865): long from
/// that it books one, whatever it has booked goes to any slot that would be
/// done with it sooner, and its batch is cut when it is ready. One never ready
/// within schedPrepareLimit is stopped and rests. A machine of a cloud provider
/// that was never measured is taken to be slow. `outcome` in tasks.jsonl may
/// be `reclaimed`. Message fields unchanged.
///
/// 78: the kind `guest`: cargo in another registered repository
/// (heavy_commands.dart kHeavyGuestRepos). It goes to cloud machines only, by
/// worker_guest.sh, or has one of heavyGuestMost places here. Nothing older is
/// sent it: a client of this generation replaces an older daemon, and one with
/// a daemon of its own never hands it to the shared one. A snapshot may say
/// `guest`. Message fields unchanged.
///
/// 79: several schedulers share a mailbox, each at a desk of its own
/// (sched_cloud_box.dart), and a wake says when it was asked for: one nobody
/// waits for any more takes no machine. cloud.local.json may say `desk` and
/// `sparing`: not even the first machine comes for a little work. Message
/// fields unchanged.
///
/// 80: coding sessions share one cloud policy. Released schedulers take a
/// private checkout's compatible native and guest jobs. Non-Cargo guests
/// use distinct verbs on the same wire. Message fields unchanged.
///
/// 81: optional additional Claude routines share a mailbox, a total machine
/// cap and independent cooldowns. Subscription 403 can recover without a
/// configuration change. Message fields unchanged.
///
/// 82: project-scoped, opt-in guest work. Recheck local permission before
/// dispatch and immediately before upload. Older shared schedulers never
/// receive these jobs. Message fields unchanged.
///
/// 83: discover portable Go, .NET, CMake and Gradle project tasks and
/// require the corresponding live cloud tools. Existing job shape.
/// The mailbox optionally requests pinned tools for a fresh worker nonce.
///
/// 84: the native libraries that Claude's machines compile are copied to the
/// mailbox of its reserve, Codex's (BUG-6902), by this daemon alone.
/// How long a machine takes to come is measured for each provider (BUG-6874).
/// Message fields unchanged.
///
/// 85: a suite that only Windows skips goes to a Linux machine as well as to
/// a Mac (BUG-6901). Message fields unchanged: a unit always named a set of
/// platforms.
///
/// 86: a shim worker whose owner set `OWN_PLATFORM_ONLY=1` (hello
/// `own_platform_only`) takes only units pinned to its platform
/// (sched_model.dart SchedNode.ownPlatformOnly, BUG-6915). Message fields
/// unchanged.
///
/// 87: a cloud machine is asked for by the time it saves the machines that are
/// there, not by how long it works itself, and a batch with new suites shows an
/// overloaded machine too; how long a job waits and what is asked for go by one
/// prediction, with the machines on their way in it, and jobs that give up when
/// they wait too long are counted for as many machines as can be asked for, not
/// for the next one alone; compiling is no part of a machine's speed, and
/// `localDone` of a test batch says in `ranMs` what its tests took alone
/// (BUG-6921). Message fields unchanged.
/// 88: a trial batch is let go once the scheduler that sent it is gone
/// (BUG-6929); what a snapshot for a cloud machine needs is asked of the
/// mailbox repository, each step with its own time (BUG-6923).
///
/// 89: jobs of coding sessions, taken from their mailbox
/// (sched_session_queue.dart).
///
/// 90: a `lease`, a `submit` or a session's job may say why it is `urgent`: it
/// goes before every other job for up to half of each machine's time
/// (sched_urgent.dart). A daemon that does not know the field takes it for an
/// ordinary one, over the delegate wire too ([kSchedDelegateOptional]).
///
/// 92 (91 was taken by an unpublished branch): a machine made for a session does its share of the tests, a slot whose
/// job is over gets ready all the same, idle cloud machines are kept as long as
/// lulls have been of late (BUG-6949). Message fields unchanged.
///
/// 93: only released code starts or replaces the machine's shared daemon, and
/// says so (sched_launch.dart SchedScope.leads, [kSchedRetireReleased],
/// BUG-6971). A small job is told by its weights at the speed measured, which
/// tasks.jsonl keeps (BUG-6969). Message fields unchanged.
///
/// 94: a batch's event stream ends with a `fushiReads` line, what each of its
/// suites looked at (BUG-6950, test_flow/suite_reads.dart). It is a line like
/// any other to the daemon. The probes `cc` and `nm`. Message fields
/// unchanged.
///
/// 96: compiling takes threads of this machine, one number for all of it
/// (sched_compile.dart, BUG-6993): native work waits for one instead of starting
/// whatever runs, and books its memory next to other compiles. A `lease` says
/// how it compiles (`compile`), with how many cargos at once (`threads`), and
/// whose step it is (`parent`); a grant's environment names the scheduler
/// ([kSchedCompileEnv], [kSchedCompileStateEnv]), which serves such a step
/// while it retires, too. A native lease without `compile` is an older
/// client's: nothing says that it will not wait inside for another compile, so
/// it does not wait for a thread and nothing waits for it to end
/// (heavy_budget.dart heavyCompileUnsaid). Older daemons on the machine start
/// native work as they did: what it books is seen, its threads are not.
///
/// 97: a coding session's own pool may ask for its first machine for any work
/// (sched_remote_cloud.dart _cloudMode, BUG-6992): `sparing` is what its config
/// says, no longer always on. Message fields unchanged.
///
/// 98: a guest command's own machine is not held to what its reproduction
/// elsewhere needs (sched_policy.dart _unitNeedsBar). A copy of the native
/// libraries to another mailbox never puts back older ones
/// (CloudBox.copyFrom), and an outage of the cloud keeps one reason for as
/// long as it lasts (SchedCloudMissed). More names of credential files stay
/// out of a guest's snapshot. Message fields unchanged.
///
/// 99: `cancel` says in `begun` which local tasks go on until their localDone:
/// a slot handed out that nobody took on is free again at once, and after
/// [kSchedGrantTaken] also when its client says nothing
/// (SchedJobHandle.localBegan). An older client's local tasks all go on, as
/// they did.
///
/// 100: the released scheduler keeps `health.json`, what it finds wrong with
/// itself (sched_health.dart), and on a session's machine has it sent. Message
/// fields unchanged.
///
/// 101: this machine's room is what is left of it now, by its control groups
/// too, and what others hold is booked (BUG-7006); a run whose frontend_server was
/// ended comes back without a verdict at once. No field changed.
///
/// 102: a cloud machine is asked for by how long the work has waited, and a
/// session's first one for any (BUG-7008). No field changed.
///
/// 103: a batch that never began its tests says nothing of the machines it did
/// not begin on, and what keeps a unit off a node is said as it was (BUG-7012).
/// Snapshots for cloud machines leave one at a time, each once, on top of one
/// the mailbox has; what does not get out counts against no machine (BUG-7013).
/// Message fields unchanged.
///
/// 104: a scheduler that is replaced gives back every request of which nothing
/// has begun, to a client that says since when it is wanted (`sinceMs` of
/// `lease` and `submit`), as `failed` with `retiring`; that one asks the next
/// scheduler, as often as it takes, and keeps its place in the queue. What an
/// older client asked for is run to its end by the scheduler it asked, as
/// before. Schedulers of one machine read the mailbox each by a ref of its own,
/// and what cannot be read here says nothing of the cloud machine (BUG-7016).
///
/// 105: the owner's machine says how a session's job goes while it runs, a job
/// of a session goes on to the next scheduler as any other does, and what a job
/// waits for names the cloud machines on their way. Message fields unchanged.
///
/// 106: assistance also takes a pull request whose fast gate, package tests or
/// extension checks queue at once, the test libraries being cached. Message
/// fields unchanged.
///
/// 107: every scheduler with one mailbox uses the same cloud machines: one
/// outbox for each, an inbox of its own for each scheduler (BUG-7018). A
/// machine another one works on is placed around, one that another asked for is
/// not asked for twice. `sessionBox` may be `box`. Message fields unchanged.
///
/// 108: which of the schedulers of a pool starts a machine is settled by a
/// push onto one branch of the mailbox, a machine is another's while it has the
/// lock there, and a snapshot is sent ahead only to a machine held here
/// (BUG-7024). Message fields unchanged.
///
/// 109: assistance also runs shards of the full run a develop commit waits
/// with in release.yml, where this machine may sign them; dist_test
/// --as-hosted. Message fields unchanged.
///
/// 110: a Linux machine may take app tests (`itest`), each start of the app with
/// a display and a session bus of its own. Message fields unchanged.
///
/// 111: a cloud machine's result counts for a release only where the owner says
/// that its mailbox is the machines' alone (`boxIsMachinesOnly`), and no
/// session has a branch there. Message fields unchanged.
///
/// 112: or where the owner says that it counts with sessions writing there
/// (`signWithSessions`). Message fields unchanged.
///
/// 113: the jobserver writes its tokens through package:fushi_ffi_view's
/// out-of-line view, as the pipes of 28 do; the node probe also looks for
/// `c++` (`cxx`). Message fields unchanged.
///
/// 114: `ci/run-named-itests.sh` is a known heavy script. Message fields
/// unchanged.
///
/// 115: a measured time of a suite is the median of its last three green ones
/// (suite_timings.dart). Message fields unchanged.
///
/// 116: a time of a red run, or of one cut off, gives way to the first green
/// one. Message fields unchanged.
///
/// 117: a checkout that develop has left behind is served by the shared
/// scheduler like any other (sched_launch.dart schedFormerlyReleased), and one
/// that still has a private one is told what to do ([schedBehindNote]). Message
/// fields unchanged.
///
/// 118: what a suite keeps busy beside its tester is told from its source
/// (dist_plan.dart distSuiteLoad); placement is the same. Message fields
/// unchanged.
///
/// 119: a client asks test_flow/heavy_scope.dart whether its run is about its
/// change; the daemon asks for the older ones (heavy_scope_rule.dart). Message
/// fields unchanged.
///
/// 120: a batch ended at its time limit says which of its suites hung
/// (`remoteDone.infra`, test_flow/hung_tests.dart); the journal says whose a
/// task was and `--status` adds it up (sched_accounts.dart); a batch's compile
/// is part of what it has to be worth (sched_policy.dart schedBatchStartMs).
///
/// 121: a suite no machine here can run whole because some of its tests need
/// another system runs the rest of them on Linux, and still counts as not run
/// (sched_dist_job.dart). Message fields unchanged.
///
/// 122: building the desktop mihon sidecar is heavy work of its own
/// (test_flow/heavy_commands.dart). Message fields unchanged.
const int kSchedGeneration = 125;

/// In place of a generation, for a peer that is this very code: it knows
/// everything this one does, also what has no number yet. It keeps the import
/// of sched_since_this.dart here when develop puts the numbers in: a branch
/// that says kSchedSinceThis in this file merges with that as it is.
const int kSchedSameCode = kSchedNoNumberYet;

/// What the shared scheduler tells a checkout of an older [generation] that
/// hands it jobs from a private scheduler: before 117 the tools there take
/// every checkout that develop has left behind for one with a scheduler of its
/// own, and its small jobs then wait for this machine's one slot.
String schedBehindNote(int generation) =>
    'THIS CHECKOUT IS BEHIND: its scheduler is generation $generation, the '
    'machine\'s is $kSchedGeneration. Its small jobs and everything that has to '
    'run here go through a private scheduler, last in line for this machine. '
    'To fix it: git fetch origin develop && git merge origin/develop';

/// Where a step of granted work asks for its compiler threads
/// (tool/compile_slot.py), in the environment of everything granted here:
/// `<port>:<protocol>:<generation>:<token>` of the scheduler that granted it.
/// Not endpoint.json: a retiring scheduler has none any more.
const String kSchedCompileEnv = 'FUSHI_COMPILE_SCHED';

/// That scheduler's state directory: where one that comes after it is found
/// (endpoint.json), and what those without any take turns by.
const String kSchedCompileStateEnv = 'FUSHI_COMPILE_STATE';

/// The hello purpose of such a step.
const String kSchedCompilePurpose = 'compile';

/// The first scheduler that knows of local batches in checkouts of their own.
const int kSchedLocalCopiesGeneration = 75;

/// The delegate wire's version: the part of the protocol
/// ([kSchedDelegateMessages], their fields in [kSchedMessageFields], and
/// what they carry -- units, work, snapshot) that a client of any
/// generation uses to hand the machine's shared daemon a job
/// (sched_client.dart; hello purpose [kSchedDelegatePurpose] with
/// `delegate` = this). The shared daemon serves such a client whatever its
/// generation as long as this number is its own. Bump it for any change of
/// those messages' fields, of what they carry, or of what the daemon does
/// with them that a client of the other number would get wrong:
/// test/tools/sched_protocol_test.dart pins the delegate surface per
/// version. A client whose number differs runs its jobs on this machine
/// only, saying why, until its branch and the shared daemon agree again.
///
/// 2: `submit` carries `priority` (generation 44); a shared daemon of
/// delegate 1 would queue a delegated gate job as normal.
const int kSchedDelegateProtocol = 2;

/// The hello purpose that asks a daemon to retire.
const String kSchedRetire = 'retire';

/// The same from released code (sched_launch.dart SchedScope.leads): what a
/// released daemon goes by before it makes room for a newer generation. Only
/// said to one that says it is released itself (SchedEndpoint.released): any
/// older one knows [kSchedRetire] alone.
const String kSchedRetireReleased = 'retire +released';

/// The hello purpose of a delegating client ([kSchedDelegateProtocol]). The
/// cloud machines its jobs may go to are named behind it like any other
/// client's (sched_model.dart schedPurposeWith): Claude's since generation
/// 70, Codex's since 71.
const String kSchedDelegatePurpose = 'delegate';

/// Whether a hello of [purpose] is a delegating client's.
bool schedDelegates(Object? purpose) =>
    purpose is String &&
    schedPurposeParts(purpose).base == kSchedDelegatePurpose;

/// The messages of the delegate wire (both ways): a job's, `placeable`
/// and `status`. Leases are never delegated: a checkout's leases stay with
/// its own daemon.
const Set<String> kSchedDelegateMessages = <String>{
  'submit',
  'localDone',
  'more',
  'cancel',
  'placeable',
  'status',
  'queued',
  'failed',
  'runLocal',
  'cancelLocal',
  'remoteStarted',
  'remoteLine',
  'note',
  'remoteDone',
  'remoteLost',
  'unplaceable',
  'jobDone',
  'jobEnded',
  'statusReply',
  'placeableReply',
  'retiring',
};

/// Messages of the delegate wire that came later: a client says them only to a
/// daemon whose generation knows them ([kSchedGiveBackGeneration]), so they
/// need no new [kSchedDelegateProtocol].
const Set<String> kSchedDelegateLater = <String>{'giveBack'};

/// Fields of the delegate wire that a daemon of the same
/// [kSchedDelegateProtocol] may not know: it drops them, and the job is right
/// without. A request that says why it is urgent is an ordinary one there,
/// where another protocol number would keep every private checkout's jobs on
/// this machine until all of them and the shared daemon agree again. One that
/// says since when it is wanted is as old as its arrival there. What a job came
/// to so far is only said to, and by, one that knows of it
/// ([kSchedPartialHandOver]).
const Map<String, Set<String>> kSchedDelegateOptional = <String, Set<String>>{
  'submit': <String>{'urgent', 'locksWorktree', 'sinceMs', 'soFar'},
  'failed': <String>{'left', 'seq', 'soFar'},
  'localDone': <String>{'cpuMs'},
  'cancel': <String>{'begun'},
  'remoteDone': <String>{'infra'},
};

/// From this client generation on a batch ended at its time limit is over
/// (`remoteDone` with `infra`): an older one is told it was lost, and its units
/// go to another machine.
const int kSchedTimedOutDone = 120;

/// From this client generation on a retiring daemon places nothing more of a
/// job that has begun: once what runs of it has ended it gives the rest back
/// (`failed` with `retiring` and what is `left`), and the client has the next
/// one do that. An older one would ask for the whole job again.
const int kSchedPartialHandOver = 125;

/// From this generation on a scheduler gives a run no slot while its checkout's
/// worktree lock is held by somebody it did not start, and takes a local task
/// back that found it held all the same (`giveBack`). Of an older one the client
/// keeps the slot and waits with it.
const int kSchedGiveBackGeneration = kSchedSinceThis;

/// The oldest client generation a daemon serves ([kSchedGeneration] is the
/// newest). Raise it -- with a new [kSchedGeneration] -- when the daemon
/// stops understanding what older clients send, and delete their form
/// outright: such a client is refused at hello with what to do (merge
/// develop), rather than kept working through a legacy branch that needs a
/// clean-up condition of its own (BUG-5737 was one, 2026-12-06).
///
/// 12: the analyze job with `tool` / `dir` (generation 12); a
/// generation-11 client sent paths relative to fushi/ without them.
const int kSchedOldestClientGeneration = 12;

/// How long a local grant may lie untaken (SchedGrantHold): its client reads
/// what it is sent at once, so past this nobody ever will.
const Duration kSchedGrantTaken = Duration(minutes: 1);

/// How long a `placeable` question waits for remote nodes not yet probed
/// (a daemon just started) before it is answered with what is known.
const Duration kSchedPlaceableProbeWait = Duration(seconds: 30);

/// Every message type and the fields it may carry (besides `t`). Encoders
/// go through [schedMessage], which rejects a field not listed here, so this
/// table is the whole wire surface.
const Map<String, List<String>> kSchedMessageFields = <String, List<String>>{
  // client -> daemon
  'hello': <String>[
    'proto',
    'generation',
    'token',
    'pid',
    'purpose',
    'distConfig',
    'delegate',
  ],
  'lease': <String>[
    'id',
    'kind',
    'label',
    'cwd',
    'worktreeRoot',
    'bookMb',
    'bookMeasured',
    'capMb',
    'light',
    'worktreeExclusive',
    'runKey',
    'waitMaxMs',
    'via',
    'urgent',
    'locksWorktree',
    'cpuKey',
    'cpuMilli',
    'compile',
    'threads',
    'parent',
    'sinceMs',
  ],
  'release': <String>['id', 'exitCode', 'peakMb', 'ranMs', 'cpuMs'],
  'submit': <String>[
    'id',
    'kind',
    'label',
    'cwd',
    'worktreeRoot',
    'units',
    'work',
    'localBookMb',
    'localBookMeasured',
    'localCapMb',
    'localAllowed',
    'snapshot',
    'flutterVersion',
    'prepareKey',
    'nodes',
    'light',
    'worktreeExclusive',
    'runKey',
    'waitMaxMs',
    'maxRunMs',
    'priority',
    'urgent',
    'locksWorktree',
    'sinceMs',
    'soFar',
  ],
  'localDone': <String>[
    'id',
    'task',
    'exitCode',
    'ranMs',
    'peakMb',
    'cpuMs',
    'infra',
  ],
  'giveBack': <String>['id', 'task', 'noCopies'],
  'more': <String>['id', 'seq', 'units', 'avoid'],
  'cancel': <String>['id', 'begun'],
  'status': <String>['id'],
  'placeable': <String>[
    'id',
    'kind',
    'works',
    'flutterVersion',
    'nodes',
    'capMb',
  ],
  'retire': <String>['generation'],
  // daemon -> client
  'welcome': <String>[
    'proto',
    'generation',
    'pid',
    'session',
    'hash',
    'delegate',
  ],
  'refuse': <String>['why', 'proto', 'generation', 'delegate'],
  'queued': <String>['id', 'ahead', 'etaMs', 'why'],
  'granted': <String>['id', 'slot', 'waitedMs', 'env', 'hold'],
  'hopeless': <String>['id', 'etaMs', 'waitedMs'],
  'superseded': <String>['id'],
  // left, seq, soFar: with retiring, of a job. The units still to run, the last
  // `more` that is in them, and what the next scheduler has to know of it.
  'failed': <String>['id', 'why', 'retiring', 'left', 'seq', 'soFar'],
  'runLocal': <String>['id', 'task', 'units', 'slot', 'env', 'hold'],
  'cancelLocal': <String>['id', 'task'],
  'remoteStarted': <String>['id', 'task', 'node', 'slot', 'units'],
  'remoteLine': <String>['id', 'task', 'line'],
  'note': <String>['id', 'text'],
  // infra: it was ended, at its time limit; its lines say which suites came
  // to a verdict, and the client asks for the others again.
  'remoteDone': <String>['id', 'task', 'node', 'exitCode', 'ranMs', 'infra'],
  'remoteLost': <String>['id', 'task', 'node', 'why'],
  'unplaceable': <String>['id', 'units', 'why', 'noNode', 'stalled'],
  'jobDone': <String>['id', 'seq'],
  'jobEnded': <String>['id', 'reason', 'etaMs', 'waitedMs', 'limitMs', 'why'],
  'statusReply': <String>['id', 'lines'],
  'placeableReply': <String>['id', 'nodes'],
  'retiring': <String>['pid'],
};

/// `jobEnded.reason` values.
const String kSchedEndHopeless = 'hopeless';
const String kSchedEndSuperseded = 'superseded';
const String kSchedEndTimedOut = 'timedOut';
const String kSchedEndCancelled = 'cancelled';
const String kSchedEndFailed = 'failed';

/// Builds message [type] with [fields] (null values are dropped). Throws
/// [ArgumentError] for an unknown type or a field the table does not list.
Map<String, Object?> schedMessage(String type, Map<String, Object?> fields) {
  final List<String>? allowed = kSchedMessageFields[type];
  if (allowed == null) throw ArgumentError('unknown message type $type');
  final Map<String, Object?> out = <String, Object?>{'t': type};
  for (final MapEntry<String, Object?> e in fields.entries) {
    if (!allowed.contains(e.key)) {
      throw ArgumentError('message $type has no field ${e.key}');
    }
    if (e.value != null) out[e.key] = e.value;
  }
  return out;
}

/// Encodes [unit] for the wire.
Map<String, Object?> schedUnitToJson(SchedUnit unit) => <String, Object?>{
  'id': unit.id,
  'path': unit.path,
  'weightMs': unit.weightMs,
  if (unit.platforms != null)
    'platforms': <String>[for (final DistPlatform p in unit.platforms!) p.name],
  if (unit.capabilities.isNotEmpty)
    'capabilities': unit.capabilities.toList()..sort(),
  if (unit.memHeavy) 'memHeavy': true,
  if (unit.guessed) 'guessed': true,
  if (unit.spawns) 'spawns': true,
  if (unit.confirms) 'confirms': true,
};

/// [units] as a daemon of [generation] can place them: without the
/// capabilities it does not probe for yet (DistHostExecutable.since), which
/// it would find on no node, this machine included, and hand the units back
/// as not placeable. It places them as it did before there were such.
List<SchedUnit> schedUnitsKnownTo(Iterable<SchedUnit> units, int generation) {
  final Set<String> unknown = <String>{
    for (final DistHostExecutable e in kDistHostExecutables)
      if (e.since > generation) e.capability,
  };
  return <SchedUnit>[
    for (final SchedUnit u in units)
      u.capabilities.any(unknown.contains)
          ? SchedUnit(
              id: u.id,
              path: u.path,
              weightMs: u.weightMs,
              platforms: u.platforms,
              capabilities: u.capabilities.difference(unknown),
              memHeavy: u.memHeavy,
              guessed: u.guessed,
              spawns: u.spawns,
              confirms: u.confirms,
            )
          : u,
  ];
}

/// Decodes a unit encoded by [schedUnitToJson].
SchedUnit schedUnitFromJson(Map<String, Object?> j) => SchedUnit(
  id: j['id']! as int,
  path: j['path']! as String,
  weightMs: j['weightMs']! as int,
  platforms: j['platforms'] == null
      ? null
      : <DistPlatform>{
          for (final Object? p in j['platforms']! as List<Object?>)
            DistPlatform.values.byName(p! as String),
        },
  capabilities: j['capabilities'] == null
      ? const <String>{}
      : (j['capabilities']! as List<Object?>).cast<String>().toSet(),
  memHeavy: j['memHeavy'] == true,
  guessed: j['guessed'] == true,
  spawns: j['spawns'] == true,
  confirms: j['confirms'] == true,
);

/// The `lease` message fields of a local lease request (sched_client.dart
/// SchedLeaseRequest) under client id [id].
Map<String, Object?> schedLeaseMessage({
  required String id,
  required HeavyKind kind,
  required String label,
  required String cwd,
  required String? worktreeRoot,
  required int bookMb,
  required bool bookMeasured,
  required int capMb,
  required bool light,
  required bool worktreeExclusive,
  required String? runKey,
  required Duration? waitMax,
  required String? via,
  String? urgent,
  bool locksWorktree = false,
  String? cpuKey,
  int? cpuMilli,
  HeavyCompile? compile,
  int? threads,
  String? parent,
  DateTime? since,
}) => schedMessage('lease', <String, Object?>{
  'id': id,
  'kind': kind.name,
  'label': label,
  'cwd': cwd,
  'worktreeRoot': worktreeRoot,
  'bookMb': bookMb,
  'bookMeasured': bookMeasured,
  'capMb': capMb,
  'light': light,
  'worktreeExclusive': worktreeExclusive,
  'runKey': runKey,
  'waitMaxMs': waitMax?.inMilliseconds,
  'via': via,
  'urgent': urgent,
  'locksWorktree': locksWorktree ? true : null,
  'cpuKey': cpuKey,
  'cpuMilli': cpuMilli,
  'compile': compile?.name,
  'threads': threads,
  'parent': parent,
  'sinceMs': since?.millisecondsSinceEpoch,
});

/// A decoded `lease` message.
class SchedLeaseWire {
  const SchedLeaseWire({
    required this.id,
    required this.kind,
    required this.label,
    required this.cwd,
    required this.worktreeRoot,
    required this.bookMb,
    this.bookMeasured = false,
    required this.capMb,
    required this.light,
    required this.worktreeExclusive,
    required this.runKey,
    required this.waitMax,
    required this.via,
    this.urgent,
    this.locksWorktree = false,
    this.cpuKey,
    this.cpuMilli,
    this.compile,
    this.threads = 1,
    this.parent,
    this.since,
  });

  final String id;
  final HeavyKind kind;
  final String label;
  final String cwd;
  final String? worktreeRoot;
  final int bookMb;

  /// [bookMb] is the client's authoritative booking for this machine (what
  /// runs of it measured here, or an explicit `heavy.dart --cap-mb`,
  /// BUG-6156; sched_model.dart schedBookMbOn books it as is); older
  /// clients do not say: an estimate.
  final bool bookMeasured;
  final int capMb;
  final bool light;
  final bool worktreeExclusive;
  final String? runKey;
  final Duration? waitMax;
  final String? via;

  /// Why it goes first (sched_urgent.dart); null: it does not.
  final String? urgent;

  /// It takes its checkout's worktree lock once it has a slot, and is given
  /// none while somebody else holds that. An older client does not say: it may
  /// be the child of who holds it.
  final bool locksWorktree;

  /// As SchedLeaseRequest.cpuKey and .cpuMilli.
  final String? cpuKey;
  final int? cpuMilli;

  /// How it compiles; null: not at all, or the client does not say
  /// (heavy_budget.dart heavyCompileUnsaid).
  final HeavyCompile? compile;

  /// How many threads a [HeavyCompile.jobserver] one keeps while it runs: one
  /// for each cargo it starts at the same time.
  final int threads;

  /// The grant (kHeavyLeaseEnv) it is a step of (tool/compile_slot.py): that
  /// one waits for it meanwhile, and what it booked is this one's to use.
  final String? parent;

  /// Since when it is wanted: before this scheduler was asked, when one that was
  /// replaced gave it back. Null: the client does not ask again when it is given
  /// back (sched_entry.dart SchedEntry does).
  final DateTime? since;

  /// [worktreeRoot] as a checkout identity (sched_model.dart SchedWorktree):
  /// what the daemon compares, never the string as the client spelled it.
  SchedWorktree? get worktree =>
      worktreeRoot == null ? null : SchedWorktree.of(worktreeRoot!);

  static SchedLeaseWire fromJson(Map<String, Object?> j) => SchedLeaseWire(
    id: j['id']! as String,
    kind: HeavyKind.values.byName(j['kind']! as String),
    label: j['label']! as String,
    cwd: schedWirePath('cwd', j['cwd']! as String)!,
    worktreeRoot: schedWirePath('worktreeRoot', j['worktreeRoot'] as String?),
    bookMb: j['bookMb']! as int,
    bookMeasured: j['bookMeasured'] == true,
    capMb: j['capMb']! as int,
    light: j['light'] == true,
    worktreeExclusive: j['worktreeExclusive'] == true,
    runKey: j['runKey'] as String?,
    waitMax: _ms(j['waitMaxMs']),
    via: j['via'] as String?,
    urgent: _reason(j['urgent']),
    locksWorktree: j['locksWorktree'] == true,
    cpuKey: j['cpuKey'] as String?,
    cpuMilli: switch (j['cpuMilli']) {
      final int n when n > 0 => n,
      _ => null,
    },
    compile: switch (j['compile']) {
      final String name => HeavyCompile.values.asNameMap()[name],
      _ => null,
    },
    threads: switch (j['threads']) {
      final int n when n > 1 => n,
      _ => 1,
    },
    parent: j['parent'] as String?,
    since: _at(j['sinceMs']),
  );
}

/// Why a unit does not go to a machine its client names with it.
const String kSchedAvoidAsked = 'red or cut short there';

/// What the scheduler that had a job before knows of it and the next one cannot
/// find out: it is given with what is `left` (`failed`) and handed on with the
/// request for that (`submit`), as it is.
class SchedSoFar {
  const SchedSoFar({
    this.begun,
    this.avoid = const <int, Map<String, String>>{},
  });

  /// When the first of it began to run: what its time limit counts from. It is
  /// no longer waiting to start, so no wait limit holds for it. Null: nothing
  /// has.
  final DateTime? begun;

  /// Unit id -> the machines it does not go to (again), each with why.
  final Map<int, Map<String, String>> avoid;

  Map<String, Object?> toJson() => <String, Object?>{
    'begunMs': ?begun?.millisecondsSinceEpoch,
    if (avoid.isNotEmpty)
      'avoid': <String, Object?>{
        for (final MapEntry<int, Map<String, String>> e in avoid.entries)
          '${e.key}': e.value,
      },
  };

  /// The field [v]; null where there is none.
  static SchedSoFar? of(Object? v) => v is! Map
      ? null
      : SchedSoFar(
          begun: _at(v['begunMs']),
          avoid: switch (v['avoid']) {
            final Map<Object?, Object?> m => <int, Map<String, String>>{
              for (final MapEntry<Object?, Object?> e in m.entries)
                int.parse('${e.key}'): schedStringMap(e.value),
            },
            _ => const <int, Map<String, String>>{},
          },
        );
}

/// A decoded `submit` message: a job request (sched_client.dart
/// SchedJobRequest) under client id [id].
class SchedSubmitWire {
  const SchedSubmitWire({
    required this.id,
    required this.kind,
    required this.label,
    required this.cwd,
    required this.worktreeRoot,
    required this.units,
    required this.work,
    required this.localBookMb,
    this.localBookMeasured = false,
    required this.localCapMb,
    required this.localAllowed,
    required this.snapshot,
    required this.flutterVersion,
    required this.prepareKey,
    required this.nodes,
    required this.light,
    required this.worktreeExclusive,
    required this.runKey,
    required this.waitMax,
    required this.maxRun,
    this.priority = SchedPriority.normal,
    this.urgent,
    this.locksWorktree = false,
    this.since,
    this.soFar,
  });

  final String id;
  final SchedJobKind kind;
  final String label;
  final String cwd;
  final String? worktreeRoot;
  final List<SchedUnit> units;
  final SchedWork work;
  final int localBookMb;

  /// [localBookMb] is the client's authoritative booking for this machine
  /// (as [SchedLeaseWire.bookMeasured]).
  final bool localBookMeasured;
  final int localCapMb;
  final bool localAllowed;
  final SchedSnapshot? snapshot;
  final String? flutterVersion;
  final String? prepareKey;
  final Set<String>? nodes;
  final bool light;
  final bool worktreeExclusive;
  final String? runKey;
  final Duration? waitMax;
  final Duration? maxRun;

  /// Its class (sched_model.dart SchedPriority.named); on the wire only when
  /// not `normal`, which is also what a submit without the field is.
  final SchedPriority priority;

  /// As [SchedLeaseWire.urgent]. Its own field and no value of [priority]: a
  /// daemon that does not know it would refuse the request.
  final String? urgent;

  /// As [SchedLeaseWire.locksWorktree].
  final bool locksWorktree;

  /// As [SchedLeaseWire.since].
  final DateTime? since;

  /// Set: the rest of a job that another scheduler had before.
  final SchedSoFar? soFar;

  /// [worktreeRoot] as a checkout identity (sched_model.dart SchedWorktree).
  SchedWorktree? get worktree =>
      worktreeRoot == null ? null : SchedWorktree.of(worktreeRoot!);

  Map<String, Object?> toJson() => schedMessage('submit', <String, Object?>{
    'id': id,
    'kind': kind.name,
    'label': label,
    'cwd': cwd,
    'worktreeRoot': worktreeRoot,
    'units': <Map<String, Object?>>[
      for (final SchedUnit u in units) schedUnitToJson(u),
    ],
    'work': work.toJson(),
    'localBookMb': localBookMb,
    'localBookMeasured': localBookMeasured,
    'localCapMb': localCapMb,
    'localAllowed': localAllowed,
    'snapshot': snapshot?.toJson(),
    'flutterVersion': flutterVersion,
    'prepareKey': prepareKey,
    'nodes': nodes == null ? null : (nodes!.toList()..sort()),
    'light': light,
    'worktreeExclusive': worktreeExclusive,
    'runKey': runKey,
    'waitMaxMs': waitMax?.inMilliseconds,
    'maxRunMs': maxRun?.inMilliseconds,
    'priority': priority == SchedPriority.normal ? null : priority.name,
    'urgent': urgent,
    'locksWorktree': locksWorktree ? true : null,
    'sinceMs': since?.millisecondsSinceEpoch,
    'soFar': soFar?.toJson(),
  });

  static SchedSubmitWire fromJson(Map<String, Object?> j) => SchedSubmitWire(
    id: j['id']! as String,
    kind: SchedJobKind.values.byName(j['kind']! as String),
    label: j['label']! as String,
    cwd: schedWirePath('cwd', j['cwd']! as String)!,
    worktreeRoot: schedWirePath('worktreeRoot', j['worktreeRoot'] as String?),
    units: <SchedUnit>[
      for (final Object? u in j['units']! as List<Object?>)
        schedUnitFromJson(
          (u! as Map<Object?, Object?>).cast<String, Object?>(),
        ),
    ],
    work: SchedWork.fromJson(
      (j['work']! as Map<Object?, Object?>).cast<String, Object?>(),
    ),
    localBookMb: j['localBookMb']! as int,
    localBookMeasured: j['localBookMeasured'] == true,
    localCapMb: j['localCapMb']! as int,
    localAllowed: j['localAllowed'] != false,
    snapshot: j['snapshot'] == null
        ? null
        : _absoluteSnapshot(
            SchedSnapshot.fromJson(
              (j['snapshot']! as Map<Object?, Object?>).cast<String, Object?>(),
            ),
          ),
    flutterVersion: j['flutterVersion'] as String?,
    prepareKey: j['prepareKey'] as String?,
    nodes: j['nodes'] == null
        ? null
        : (j['nodes']! as List<Object?>).cast<String>().toSet(),
    light: j['light'] == true,
    worktreeExclusive: j['worktreeExclusive'] == true,
    runKey: j['runKey'] as String?,
    waitMax: _ms(j['waitMaxMs']),
    maxRun: _ms(j['maxRunMs']),
    priority: schedPriorityFromWire(j['priority']),
    urgent: _reason(j['urgent']),
    locksWorktree: j['locksWorktree'] == true,
    since: _at(j['sinceMs']),
    soFar: SchedSoFar.of(j['soFar']),
  );
}

/// A `priority` field as sent ([SchedSubmitWire.toJson]): absent is
/// [SchedPriority.normal], and so is a name of no class here: one a newer
/// client knows is a matter of order, no reason to fail its request. What is
/// no name at all fails it (FormatException).
SchedPriority schedPriorityFromWire(Object? v) => switch (v) {
  null => SchedPriority.normal,
  final String name => SchedPriority.parse(name) ?? SchedPriority.normal,
  _ => throw FormatException('unknown priority $v'),
};

/// An `urgent` field: the reason, or null for one that says nothing.
String? _reason(Object? v) => v is String && v.trim().isNotEmpty ? v : null;

DateTime? _at(Object? v) =>
    v is int ? DateTime.fromMillisecondsSinceEpoch(v) : null;

/// How long ago a request may say it was wanted ([SchedSubmitWire.since]): no
/// clock that is off puts one before everybody for good.
const Duration kSchedSinceMost = Duration(hours: 24);

/// An optional millisecond field as a duration.
Duration? schedMs(Object? v) => _ms(v);

Duration? _ms(Object? v) => v is int ? Duration(milliseconds: v) : null;

/// [value] of path field [field] as the daemon takes it: absolute only. The
/// daemon runs with <state>/sched as its working directory, so a relative
/// path would silently name something under it; the request fails instead
/// (FormatException). Null stays null.
String? schedWirePath(String field, String? value) {
  if (value == null) return null;
  if (!File(value).isAbsolute) {
    throw FormatException('$field is not absolute: $value');
  }
  return value;
}

SchedSnapshot _absoluteSnapshot(SchedSnapshot s) {
  schedWirePath('snapshot.repoRoot', s.repoRoot);
  return s;
}

/// String map (`env`) from a decoded message.
Map<String, String> schedStringMap(Object? v) => v is Map
    ? <String, String>{
        for (final MapEntry<Object?, Object?> e in v.entries)
          '${e.key}': '${e.value}',
      }
    : const <String, String>{};

/// Int list (`units`) from a decoded message.
List<int> schedIntList(Object? v) =>
    v is List ? <int>[for (final Object? e in v) e! as int] : const <int>[];

/// One end of a connection: decoded messages in, encoded messages out.
class SchedWire {
  SchedWire(this.socket) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    _sub = utf8.decoder
        .bind(socket)
        .transform(const LineSplitter())
        .listen(
          _line,
          onError: (Object e) => _close(e),
          onDone: () => _close(null),
          cancelOnError: true,
        );
    // A write that fails (the peer reset the connection: errno 54 on macOS
    // when a client process ends with a reply in flight) completes the
    // socket's sink with the error. It ends this connection like a read
    // error; left unheard it is an uncaught error of the whole process.
    socket.done.then<void>((_) {}, onError: (Object e) => _close(e));
  }

  final Socket socket;
  late final StreamSubscription<String> _sub;
  final StreamController<Map<String, Object?>> _in =
      StreamController<Map<String, Object?>>();
  final Completer<Object?> _closed = Completer<Object?>();
  bool _isClosed = false;

  /// Every decoded message, in order. Ends when the connection does.
  Stream<Map<String, Object?>> get messages => _in.stream;

  /// Completes (with the error, or null) once the connection is gone.
  Future<Object?> get closed => _closed.future;
  bool get isClosed => _isClosed;

  void _line(String line) {
    if (line.trim().isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException catch (e) {
      _close(e);
      return;
    }
    if (decoded is! Map) {
      _close(FormatException('not a message: $line'));
      return;
    }
    _in.add(decoded.cast<String, Object?>());
  }

  /// Sends [message] (built with [schedMessage]); a no-op once closed.
  void send(Map<String, Object?> message) {
    if (_isClosed) return;
    try {
      socket.write('${jsonEncode(message)}\n');
    } on Object catch (e) {
      _close(e);
    }
  }

  /// Flushes what was sent and closes the connection.
  Future<void> close() async {
    if (_isClosed) return;
    try {
      await socket.flush();
    } on Object {
      // Already broken: closing is all that is left.
    }
    socket.destroy();
    _close(null);
  }

  void _close(Object? error) {
    if (_isClosed) return;
    _isClosed = true;
    unawaited(_sub.cancel());
    socket.destroy();
    unawaited(_in.close());
    _closed.complete(error);
  }
}

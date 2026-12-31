// Urgent work: what makes everybody faster or unblocks them (a speed-up or a
// repair), with a line saying why ([SchedPriority.urgent]; who may ask:
// test_flow/heavy_urgent.dart). It goes before every other job, the small jobs
// of somebody writing code (sched_quick.dart) and the merge gate included, and
// may starve none of them: on a machine it and the others go first in turns
// (sched_share.dart says how, and why both sides are safe). What counts is the
// time in which it keeps somebody out who would run there without it:
//
//  - Of that it has at most [kSchedUrgentShare], over the days, however many
//    slots, lanes or how much memory the machine has. The others together get
//    at least about half of what they would have without it.
//  - Time in which it keeps nobody out is not counted: it has all of a machine
//    nobody waits for, and what lies idle beside the others' work. While it
//    does that it still leaves free what the next of them needs.
//  - It has its half in return, whatever keeps the others off: an analyze that
//    waits because the merge gate always has the memory is kept out by the
//    gate, and holds up no urgent work. Time in which nobody could have the
//    machine (it is down, another scheduler has it) counts for neither side.
//    Where one batch of the others takes more than twice [kSchedUrgentGrace]
//    urgent work has that much, or one of its own, for each of them, which may
//    be less than half.
//
// How long the first in line of the others waits: until what runs is over and
// at most twice [kSchedUrgentGrace] and one whole urgent batch more. What runs
// is never stopped, and that may be the others' own: a batch of theirs of 600
// minutes on one of two slots leaves the other to urgent work until it ends,
// each side having one. And it is all of the others together who have their
// half, in the order they have among themselves: while the merge gate always
// has something waiting that is the gate's, and an ordinary job may get none of
// it; on two slots even while the gate has one batch at a time.
//
// Among each other urgent jobs go in the order they came. While it is the
// others' turn an urgent job goes after all of them (a small one stays a small
// one), and starts only what takes nothing from those who wait
// (sched_policy.dart _Round.leavesRoom).
import 'sched_share.dart';

/// Half: whatever else is asked for, the other half of the time is everybody's.
const double kSchedUrgentShare = 0.5;

/// For how long urgent work that owes nothing keeps others out in a row, in
/// short batches, before it is their turn. Longer than what the small jobs
/// have (sched_quick.dart): it may be an analyze or a build of 10 to 30
/// minutes.
const Duration kSchedUrgentGrace = Duration(minutes: 15);

/// What urgent work owes before any has run.
const SchedShare kSchedUrgentNone = SchedShare(
  share: kSchedUrgentShare,
  grace: kSchedUrgentGrace,
);

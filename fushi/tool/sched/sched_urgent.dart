// Urgent work: what makes everybody faster or unblocks them (a speed-up or a
// repair), with a line saying why ([SchedPriority.urgent]; who may ask:
// test_flow/heavy_urgent.dart). It goes before every other job, the small jobs
// of somebody writing code (sched_quick.dart) and the merge gate included, and
// may starve none of them: at each place it goes first only while it owes the
// others who wait there less than [kSchedUrgentGrace], and what it owes is paid
// by what they then get (sched_share.dart says how, and what follows from it).
//
// So whatever the machine's slots, memory and capabilities: in the long run
// urgent work keeps those who wait for a place waiting for at most
// [kSchedUrgentShare] of its time, and has all of it while nobody waits.
// Memory is the whole machine's: urgent work in one place of it (an analyze in
// a light lane) that has what somebody needs in another owes it there. Time in
// which nobody could have the place (the machine is down, others hold it)
// counts for neither side.
//
// How long the first in line of the others waits there: until what runs is
// over and at most [kSchedUrgentGrace] more of short urgent batches, or the one
// whole batch that begins within it. What runs is never stopped, and that may
// be the others' own: their longest batch pays for as much urgent work beside
// it, so on two slots one of 600 minutes leaves the other slot to urgent
// batches until it ends. And it is all of the others together who are paid,
// in the order they have among themselves: while the merge gate always has
// something waiting, that half is the gate's and an ordinary job may get none
// of it; on two slots even while the gate has one batch at a time.
//
// Past its share an urgent job goes after all the others (a small one stays a
// small one), and leaves free the memory that one of them waits for
// (sched_policy.dart _Round.owedRoom).
import 'sched_share.dart';

/// Half: whatever else is asked for, the other half of the time is everybody's.
const double kSchedUrgentShare = 0.5;

/// How much slot time of a place urgent work that owes nothing there takes in
/// a row, in short batches, ahead of others. Longer than what the small jobs
/// have (sched_quick.dart): it may be an analyze or a build of 10 to 30
/// minutes. The same for a machine of one slot and of many: how many of them
/// the others could use is not known.
const Duration kSchedUrgentGrace = Duration(minutes: 15);

/// What urgent work owes before any has run.
const SchedShare kSchedUrgentNone = SchedShare(
  share: kSchedUrgentShare,
  grace: kSchedUrgentGrace,
);

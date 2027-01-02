/// Stands for the number the next scheduler will get, wherever one has to say
/// since when something is known: `since: kSchedSinceThis`, or
/// `const int kSchedXxxGeneration = kSchedSinceThis;`.
///
/// Nobody can write that number: it is given on develop, after the merge
/// (tool/sched_generation.dart --settle), and that puts it in this one's place
/// and takes the import of this file out again where nothing else needs it.
/// Until then it is above every
/// number there is, so no scheduler that is running is taken for one that knows
/// of it. In the scheduler's own sources only: nothing replaces it in a test.
const int kSchedSinceThis = kSchedNoNumberYet;

/// Above every number there is. Not replaced on develop.
const int kSchedNoNumberYet = 1 << 30;

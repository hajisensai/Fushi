// SshSchedRemote: the SchedRemote (sched_remote.dart) of a dist worker
// reached over ssh, trusted (scripts sent over stdin, plain shell) or shim
// (only the verbs ~/.fushi-worker/shim allows).

import 'sched_remote.dart';

/// The remote nodes of the workers config at [configPath]
/// (workers.local.json): every worker except `kind: local`, one node per
/// worker (its `slots` become the node's slots). Throws FormatException with
/// the reason when the file is missing or invalid.
List<SchedRemote> createSchedRemotes(String configPath) =>
    throw UnimplementedError('sched_remote_ssh: createSchedRemotes');

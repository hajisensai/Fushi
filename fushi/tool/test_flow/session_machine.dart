// Whether this machine is somebody's own or was made for a session: what may be
// deleted here when the disk is short (../disk/room.dart) and whether work is
// kept off it (../sched/sched_model.dart SchedNode.attended) both go by it.
import 'dart:io';

/// In the installation's directory, written by tool/cloud_session/setup.sh.
const String kDisposableMark = 'disposable-machine';

/// A machine made for a session or a job and thrown away after it: Anthropic
/// says so of its own, tool/cloud_session/setup.sh leaves [kDisposableMark]
/// on the others it is run on. Not the mere name of an installation
/// (FUSHI_CLOUD_BASE): tool/cloud_units/env.sh sets that wherever it is read,
/// on somebody's own computer too. Unknown is somebody's own.
bool isSessionMachine(Map<String, String> env) {
  if (env['CLAUDE_CODE_REMOTE'] == 'true') return true;
  final String base = env['FUSHI_CLOUD_BASE'] ?? '';
  return base.isNotEmpty && File('$base/$kDisposableMark').existsSync();
}

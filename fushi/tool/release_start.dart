// Starts a release by hand, on the owner's machine (docs/agent/release.md
// "手动发版"):
//
//   dart tool/release_start.dart beta                 # the tip of develop
//   dart tool/release_start.dart beta 6216 a1b2c3d4   # with these in it
//   dart tool/release_start.dart formal               # the beta that was tried
//   dart tool/release_start.dart resume-debug
//
// The same as `fushi-handoff release` from a cloud session (cloud_release.dart):
// both workflows from one commit whose analysis and guards are green, or
// nothing and what is red. It starts at once and is published without anybody's
// approval: only when the user said so.

import 'dart:io';

import 'cloud_handoff.dart' show HandoffOutcome, releaseNow;
import 'cloud_release.dart';
import 'test_flow/gh.dart' show kLocalGateDefaultRepo;

Future<void> main(List<String> args) async {
  final String channel = args.firstOrNull ?? '';
  final List<String> needs = args.skip(1).toList();
  if (!(kCloudReleaseChannels.contains(channel) &&
          needs.every(kCloudReleaseNeed.hasMatch)) &&
      !(channel == kCloudReleaseResumeDebug && needs.isEmpty)) {
    stderr.writeln(
      'usage: dart tool/release_start.dart '
      '<${kCloudReleaseChannels.join('|')}> [<PR or commit>...] | '
      '$kCloudReleaseResumeDebug',
    );
    exitCode = 64;
    return;
  }
  final HandoffOutcome o = await releaseNow(
    repo: kLocalGateDefaultRepo,
    root: File.fromUri(Platform.script).absolute.parent.parent.parent.path,
    channel: channel,
    needs: needs,
  );
  (o.state == 'done' ? stdout : stderr).writeln('${o.state}: ${o.note}');
  exitCode = o.state == 'done' ? 0 : 1;
}

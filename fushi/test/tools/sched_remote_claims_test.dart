// Contract of tool/sched/sched_remote_claims.dart and
// tool/sched/sched_machine_record.dart: the machine's record of a remote
// slot is shared by every scheduler of the machine -- across processes, by
// an OS lock -- and survives a write cut short.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_machine_record.dart';
import '../../tool/sched/sched_remote_claims.dart';

/// The SDK's dart next to the running flutter (FLUTTER_ROOT is set by the
/// flutter tool).
String _dart() {
  final String? root = Platform.environment['FLUTTER_ROOT'];
  final String exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final File f = File('$root/bin/cache/dart-sdk/bin/$exe');
  if (root == null || !f.existsSync()) {
    fail('no dart next to FLUTTER_ROOT ($root) to hold a lock in a child');
  }
  return f.path;
}

/// A child process holding an exclusive lock on its argument until its
/// stdin closes: another scheduler of the machine.
const String _holdLockScript = '''
import 'dart:io';

void main(List<String> args) {
  final RandomAccessFile f = File(args[0]).openSync(mode: FileMode.append);
  f.lockSync(FileLock.exclusive);
  stdout.writeln('locked');
  stdin.listen((_) {}, onDone: () {
    f.closeSync();
    exit(0);
  });
}
''';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('sched_claims_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing on Windows; the OS temp cleaner gets it.
    }
  });

  SchedRemoteSlotClaim slotOf(String owner) => SchedRemoteClaims(
    Directory('${tmp.path}/remote-slots'),
    owner: owner,
  ).slot(node: 'self-mac', host: 'me@mac', checkout: 'work');

  // Review of #4869: with the OS lock probe skipped (only this process's
  // own claims looked at), every in-process case still passed.
  test('a claim another process holds is not taken, and says who holds '
      'it; once that process is gone it is taken', () async {
    final SchedRemoteSlotClaim mine = slotOf('scheduler A');
    expect(mine.tryClaim(), isTrue);
    mine.write(
      const SchedRemoteSlotRecord(
        tenure: '20261204-120000-aaaa',
        held: true,
        user: 'scheduler B (pid 42)',
        inUse: true,
      ),
    );
    mine.unclaim();

    final File script = File('${tmp.path}/hold.dart')
      ..writeAsStringSync(_holdLockScript);
    final Process holder = await Process.start(_dart(), <String>[
      script.path,
      mine.lockPath,
    ]);
    try {
      await holder.stdout
          .transform(const SystemEncoding().decoder)
          .firstWhere((String l) => l.contains('locked'))
          .timeout(const Duration(seconds: 60));
      final SchedRemoteSlotClaim other = slotOf('scheduler C');
      expect(other.tryClaim(), isFalse);
      expect(other.claimed, isFalse);
      expect(other.usedElsewhere(), 'scheduler B (pid 42)');
    } finally {
      await holder.stdin.close();
      await holder.exitCode;
    }
    final SchedRemoteSlotClaim after = slotOf('scheduler C');
    expect(after.usedElsewhere(), isNull);
    expect(after.tryClaim(), isTrue);
    expect(after.read().tenure, '20261204-120000-aaaa');
    after.unclaim();
  });

  test('in one process a second claim object is turned away too (config '
      'reload, tests)', () {
    final SchedRemoteSlotClaim a = slotOf('scheduler A');
    final SchedRemoteSlotClaim b = slotOf('scheduler B');
    expect(a.tryClaim(), isTrue);
    a.write(const SchedRemoteSlotRecord(user: 'scheduler A', inUse: true));
    expect(b.tryClaim(), isFalse);
    expect(b.usedElsewhere(), 'scheduler A');
    a.unclaim();
    expect(b.tryClaim(), isTrue);
    b.unclaim();
  });

  // Review of #4869: the record was one file written in place; a crash in
  // the middle of a write left it empty and the slot's tenure was lost.
  test('a record write cut short leaves the last one written whole', () {
    final SchedMachineRecord r = SchedMachineRecord('${tmp.path}/rec');
    expect(r.read(), isNull);
    expect(r.write(<String, Object?>{'tenure': 'T1'}), 1);
    expect(r.write(<String, Object?>{'tenure': 'T2'}), 2);
    expect(r.read()!.data, <String, Object?>{'tenure': 'T2'});

    // The next write goes to the copy holding T1 and is cut short: torn
    // halfway, then truncated to nothing.
    final File a = File('${tmp.path}/rec.a.json');
    final File b = File('${tmp.path}/rec.b.json');
    final File older = a.readAsStringSync().contains('T1') ? a : b;
    final String whole = older.readAsStringSync();
    older.writeAsStringSync(whole.substring(0, whole.length ~/ 2));
    expect(r.read()!.data, <String, Object?>{'tenure': 'T2'});
    older.writeAsStringSync('');
    expect(r.read()!.data, <String, Object?>{'tenure': 'T2'});

    // A copy whose data does not match its checksum is passed over too.
    final String newer = (older == a ? b : a).readAsStringSync();
    (older == a ? b : a).writeAsStringSync(newer.replaceFirst('T2', 'T9'));
    expect(r.read(), isNull, reason: 'neither copy is whole any more');

    // Writing on goes on from what is whole.
    expect(r.write(<String, Object?>{'tenure': 'T3'}), 1);
    expect(r.write(<String, Object?>{'tenure': 'T4'}), 2);
    expect(r.read()!.data, <String, Object?>{'tenure': 'T4'});
  });

  test('the slot record round-trips through the two copies', () {
    final SchedRemoteSlotClaim c = slotOf('scheduler A');
    expect(c.read().tenure, isNull);
    expect(c.tryClaim(), isTrue);
    for (int i = 0; i < 5; i++) {
      c.write(
        SchedRemoteSlotRecord(
          tenure: '20261204-12000$i-aaaa',
          held: true,
          have: <String>{'c$i'},
          warm: 'c$i',
          userToken: 'tok',
        ),
      );
      final SchedRemoteSlotRecord back = c.read();
      expect(back.tenure, '20261204-12000$i-aaaa');
      expect(back.held, isTrue);
      expect(back.have, <String>{'c$i'});
      expect(back.warm, 'c$i');
    }
    c.unclaim();
  });
}

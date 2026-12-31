// Keeps this machine's disk from filling up with what our tools made and can
// make again (fushi/tool/disk/room.dart: the rules; disk/products.dart: what).
//
//   dart fushi/tool/disk_room.dart [report] [--short]
//       only looks: what a cleanup would delete, what stays and why, what
//       takes the most room. --short: as if the disk were short.
//   dart fushi/tool/disk_room.dart clean [--short]
//       deletes it.
//   dart fushi/tool/disk_room.dart session [--if-short]
//       clean, in one line, for tool/cloud_session/start.sh. --if-short: only
//       when a disk is short, else nothing and no line.
//
// Options: --checkout=<dir> (repeatable; default: the repository this file is
// in): a checkout of a repository to look at, with all its worktrees.
//
// Every heavy run comes through [HeavyRoom] as well (tool/heavy.dart): a
// disk that is short is cleaned up before it starts, one that still is refuses
// it, and every [kDiskSweepEvery] idle things go in the background.
//
// FUSHI_DISK_ROOM=off turns all of it off; FUSHI_DISK_*_GB the levels
// (disk/free_space.dart). Log: <heavy state dir>/disk-room/log.txt.
import 'dart:io';
import 'dart:isolate';

import 'disk/free_space.dart';
import 'disk/lasting_output.dart';
import 'disk/room.dart';
import 'test_flow/heavy_budget.dart' show heavyLeaseSkipReason;

/// How often idle things are looked for while nothing is short.
const Duration kDiskSweepEvery = Duration(hours: 6);

/// A cleanup that could not free enough on a disk is not tried again for this
/// long, while a run can start all the same: somebody's disk may be nearly full
/// for months.
const Duration kDiskShortEvery = Duration(minutes: 30);

const String _usage =
    'usage: dart fushi/tool/disk_room.dart [report|clean|session] [--short] '
    '[--checkout=<dir>]...';

/// Its output may go to a file on the disk it makes room on.
Future<void> main(List<String> args) => withLastingOutput(() => _main(args));

Future<void> _main(List<String> args) async {
  final List<String> words = args
      .where((String a) => !a.startsWith('--'))
      .toList();
  final String command = words.isEmpty ? 'report' : words.first;
  final List<String> given = <String>[
    for (final String a in args)
      if (a.startsWith('--checkout=')) a.substring('--checkout='.length),
  ];
  if (words.length > 1 ||
      !const <String>{'report', 'clean', 'session'}.contains(command) ||
      args.any(
        (String a) =>
            a.startsWith('--') &&
            a != '--short' &&
            !(a == '--if-short' && command == 'session') &&
            !a.startsWith('--checkout='),
      )) {
    stderr.writeln(_usage);
    exit(64);
  }
  final bool report = command == 'report';
  if (!report && _off(Platform.environment)) {
    stdout.writeln('Disk: cleanup is off (FUSHI_DISK_ROOM=off).');
    return;
  }
  final DiskRoom room = DiskRoom.here(
    roots: <String>[
      File.fromUri(Platform.script).parent.parent.parent.path,
      ...given,
    ],
    dryRun: report,
  );
  if (args.contains('--if-short') && !room.written().any(room.isShort)) return;
  final DiskReport? r = await room.clean(
    shortNow: args.contains('--short') ? true : null,
  );
  if (r == null) {
    stdout.writeln('Disk: another process is cleaning up.');
    return;
  }
  if (command == 'session') {
    stdout.writeln(
      r.summary +
          (r.after.any(room.isShort)
              ? ' Little is left: see what takes it with '
                    'dart fushi/tool/disk_room.dart'
              : ''),
    );
    return;
  }
  room.describe(r).forEach(stdout.writeln);
}

bool _off(Map<String, String> env) =>
    (env['FUSHI_DISK_ROOM'] ?? '').toLowerCase() == 'off';

/// Sees to it that a heavy run about to start has room to write.
///
/// Two steps, because a run writes to the disk before it is known what it is:
/// [clear] before the first of that (the SDK entry: with nothing left it fails,
/// and a run that ends there never gets to the cleanup), [refusal] when it is
/// about to start.
class HeavyRoom {
  HeavyRoom._(this._room, this._log, this._background);

  /// [checkout]: where it runs (null: elsewhere). [background] starts a cleanup
  /// of idle things that nobody waits for. Null when it is not to be looked
  /// after: turned off, in CI (its machines are new each time), inside another
  /// run (let in with that one), and with a state directory of its own (a
  /// test's).
  static HeavyRoom? forRun({
    required String? checkout,
    required void Function(String line) log,
    Map<String, String>? environment,
    DiskRoom? room,
    Future<void> Function(DiskRoom room) background = _sweepInBackground,
  }) {
    final Map<String, String> env = environment ?? Platform.environment;
    if (_off(env) ||
        heavyLeaseSkipReason(env) != null ||
        (room == null && (env['FUSHI_HEAVY_DIR'] ?? '').isNotEmpty)) {
      return null;
    }
    return HeavyRoom._(
      room ??
          DiskRoom.here(
            roots: <String>[
              File.fromUri(Platform.script).parent.parent.parent.path,
              ?checkout,
            ],
            spare: checkout,
          ),
      log,
      background,
    );
  }

  final DiskRoom _room;
  final void Function(String line) _log;
  final Future<void> Function(DiskRoom room) _background;

  bool _swept = false;
  bool _cleaned = false;
  DiskReport? _done;

  static int Function(DiskLevels l) _floor({required bool build}) =>
      (DiskLevels l) => build ? l.buildFloor : l.floor;

  List<DiskVolume> _full(List<DiskVolume> disks, {required bool build}) =>
      <DiskVolume>[
        for (final DiskVolume v in disks)
          if (_room.levels.lacks(v, _floor(build: build))) v,
      ];

  /// Cleans up when a disk it writes to is short. [build]: it is one, and
  /// writes more than a test.
  Future<void> clear({bool build = false}) async {
    if (_cleaned) return;
    final List<DiskVolume> disks = _room.written();
    final ({DateTime at, Set<String> short})? last = _room.last();
    final Duration since = last == null
        ? const Duration(days: 365)
        : DateTime.now().difference(last.at);
    final List<DiskVolume> short = disks.where(_room.isShort).toList();
    if (short.isEmpty) {
      if (disks.isNotEmpty && since >= kDiskSweepEvery && !_swept) {
        _swept = true;
        await _background(_room);
      }
      return;
    }
    if (_full(disks, build: build).isEmpty &&
        since < kDiskShortEvery &&
        short.every((DiskVolume v) => last!.short.contains(v.id))) {
      return;
    }
    _log(
      'heavy: the disk is short (${short.map((DiskVolume v) => '${v.left} free on ${v.at}').join(', ')}); '
      'cleaning up first',
    );
    _cleaned = true;
    _done = await _room.clean(wait: const Duration(minutes: 5));
    if (_done case final DiskReport done) _log('heavy: ${done.summary}');
  }

  /// Why [what] does not start, or null when there is room for it.
  Future<String?> refusal({required String what, required bool build}) async {
    await clear(build: build);
    final List<DiskVolume> still = _full(_room.written(), build: build);
    if (still.isEmpty) return null;
    final Set<String> ids = still.map((DiskVolume v) => v.id).toSet();
    final List<String> stays = <String>[
      for (final DiskFind f in <DiskFind>[
        ...?_done?.kept,
      ]..sort((DiskFind a, DiskFind b) => b.bytes.compareTo(a.bytes)))
        if (f.bytes >= 50 << 20 && ids.contains(_room.diskOf(f.path)))
          '  ${sizeText(f.bytes)}  ${f.path}  (${f.keep ?? 'not deleted'})',
    ];
    return <String>[
      for (final DiskVolume v in still)
        'heavy: NOT STARTED - the disk is full: ${v.left} can be '
            'written on ${v.at}, $what needs '
            '${sizeText(_floor(build: build)(_room.levels.on(v.total)))}; it would fail halfway',
      'takes the most room:',
      for (final ({String path, int bytes, String? hint}) t in _room.takers(
        on: ids,
      ))
        '  ${sizeText(t.bytes)}  ${t.path}'
            '${t.hint == null ? '' : '  (${t.hint})'}',
      if (stays.isNotEmpty)
        'can be made again, but is in use or was just made:',
      ...stays.take(10),
      for (final String n in (_done?.notes ?? const <String>[]).take(5))
        'could not: $n',
      'what was deleted: ${_room.logFile.path}. Delete something of the above '
          'that you know is not needed, then run it again.',
      'If you know that this run needs less: '
          '${build ? 'FUSHI_DISK_BUILD_FLOOR_GB' : 'FUSHI_DISK_FLOOR_GB'}=<GB> '
          'sets what has to be free, FUSHI_DISK_ROOM=off runs it without '
          'looking at the disk or cleaning up.',
    ].join('\n');
  }
}

Future<void> _sweepInBackground(DiskRoom room) async {
  final Uri? packages = Isolate.packageConfigSync;
  await Process.start(Platform.resolvedExecutable, <String>[
    if (packages != null) '--packages=${packages.toFilePath()}',
    File.fromUri(
      Platform.script,
    ).parent.uri.resolve('disk_room.dart').toFilePath(),
    'clean',
    for (final String root in room.roots) '--checkout=$root',
  ], mode: ProcessStartMode.detached);
}

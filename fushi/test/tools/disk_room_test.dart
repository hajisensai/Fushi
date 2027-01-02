// tool/disk_room.dart 与 disk/room.dart：只删登记过、没人用、git 忽略的产物。全部在临时目录里
// 真删；`now` 拨快十天，新建的东西就都「闲了十天」。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/disk/free_space.dart';
import '../../tool/disk/open_paths.dart';
import '../../tool/disk/room.dart';
import '../../tool/disk/products.dart';
import '../../tool/disk_room.dart';
import '../helpers/sdk_dart_executable.dart';
import '../helpers/small_disk.dart';

const int _mib = 1 << 20;

/// [_d] on a disk with not a block left.
class _FullDirectory implements Directory {
  _FullDirectory(this._d, {required this.names});

  final Directory _d;

  /// Nor room for a longer name.
  final bool names;

  Never _full(String what) => throw FileSystemException(
    what,
    path,
    const OSError('No space left on device', 28),
  );

  @override
  void createSync({bool recursive = false}) {
    if (!existsSync()) _full('Creation failed');
  }

  @override
  Directory renameSync(String newPath) =>
      names ? _full('Rename failed') : _d.renameSync(newPath);

  @override
  String get path => _d.path;
  @override
  Uri get uri => _d.uri;
  @override
  bool existsSync() => _d.existsSync();
  @override
  Directory get parent => _d.parent;
  @override
  Directory get absolute => _d.absolute;
  @override
  FileStat statSync() => _d.statSync();
  @override
  String resolveSymbolicLinksSync() => _d.resolveSymbolicLinksSync();
  @override
  void deleteSync({bool recursive = false}) =>
      _d.deleteSync(recursive: recursive);
  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => _d.listSync(recursive: recursive, followLinks: followLinks);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// [six] capitals as Dart's createTemp has them on this system: that is all it
/// uses on Linux; on macOS small ones come between, and six capitals are a
/// person's word, which stays (products.dart tempEntry).
String random(String six) => Platform.isMacOS
    ? <String>[
        for (int i = 0; i < six.length; i++)
          i.isEven ? six[i].toLowerCase() : six[i],
      ].join()
    : six;

void main() {
  late Directory tmp;
  late String root;
  late String temp;
  late Directory heavy;
  final DateTime later = DateTime.now().add(const Duration(days: 20));

  String git(String at, List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>['-C', at, ...args]);
    expect(r.exitCode, 0, reason: 'git $args: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  void commit(String at) {
    git(at, <String>['add', '-A']);
    git(at, <String>[
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@example.invalid',
      '-c',
      'commit.gpgsign=false',
      'commit',
      '--quiet',
      '-m',
      'x',
    ]);
  }

  /// As createTemp makes it: nobody else may look into it.
  void private(String path) {
    if (!Platform.isWindows) {
      expect(Process.runSync('chmod', <String>['700', path]).exitCode, 0);
    }
  }

  void makeRepo(String at) {
    Directory('$at/fushi').createSync(recursive: true);
    File('$at/fushi/pubspec.yaml').writeAsStringSync('name: fushi\n');
    File(
      '$at/.gitignore',
    ).writeAsStringSync('target/\n/fushi/build/\n.dart_tool/\n.codex-test/\n');
    git(at, <String>['init', '--quiet']);
    commit(at);
  }

  /// A directory with 1 MiB in it, last written [idle] before [later].
  String product(String path, {Duration? idle, int bytes = _mib}) {
    final File f = File('$path/deep/data')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(bytes, 1));
    if (idle != null) f.setLastModifiedSync(later.subtract(idle));
    if (path.startsWith('$temp/')) private(path);
    return path;
  }

  setUp(() {
    // macOS: the temporary directory is behind a link, and what is logged is not.
    tmp = Directory(
      Directory.systemTemp
          .createTempSync('fushi_disk_room_')
          .resolveSymbolicLinksSync(),
    );
    final String base = tmp.resolveSymbolicLinksSync().replaceAll(r'\', '/');
    root = '$base/repo';
    temp = '$base/tmp';
    heavy = Directory('$base/heavy');
    Directory(temp).createSync();
    makeRepo(root);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  DiskRoom room({
    int? Function(String)? free,
    DiskLevels levels = const DiskLevels(),
    bool dryRun = false,
    bool ownMachine = false,
    String? spare,
    DateTime? now,
    DiskVolume? Function(String)? volume,
    OpenPaths? Function()? openPaths,
    List<String> repositories = const <String>[],
  }) => DiskRoom(
    repositories: repositories,
    roots: <String>[root],
    temp: temp,
    heavyDir: heavy,
    // Nothing of this machine's own: these really delete.
    environment: <String, String>{
      ...Platform.environment,
      'HOME': tmp.path,
      'FUSHI_CLOUD_BASE': '${tmp.path}/cloud',
    },
    levels: levels,
    ownMachine: ownMachine,
    stores: false,
    spare: spare,
    dryRun: dryRun,
    now: () => now ?? later,
    openPaths: openPaths,
    volume:
        volume ??
        (String p) => DiskVolume(
          id: 'one',
          at: '/',
          free: (free ?? (_) => 100 * kGiB)(p),
          total: null,
        ),
  );

  bool there(String p) => Directory(p).existsSync();

  test('deletes what is registered and idle, in every worktree', () async {
    final String wt = '${tmp.path}/wt';
    git(root, <String>['worktree', 'add', '--quiet', '--detach', wt]);
    final List<String> go = <String>[
      product('$root/native/a/target'),
      product('$wt/native/b/target'),
      product('$root/fushi/build/test_cache'),
      product('$temp/flutter_tools.${random('ABCDEF')}'),
    ];
    final List<String> stay = <String>[
      product('$root/native/a/prebuilt'),
      product('$root/native/a/targets'),
      product('$root/fushi/lib/target'),
      product('$temp/somebody-elses'),
      product('$temp/flutter_tools.notes'),
    ];
    final DiskReport r = (await room().clean())!;
    expect(go.where(there), isEmpty);
    expect(stay.where(there), stay);
    expect(r.bytes, 4 * _mib);
    expect(r.summary, contains('4 MB nobody used'));
    // Nothing of the deleting itself is left.
    expect(
      Directory(
        '$root/native/a',
      ).listSync().map((FileSystemEntity e) => e.path),
      unorderedEquals(<String>[
        '$root/native/a/prebuilt',
        '$root/native/a/targets',
      ]),
    );
    final String log = File(
      '${heavy.path}/disk-room/log.txt',
    ).readAsStringSync();
    expect(log, contains('$root/native/a/target'));
    expect(log, contains('unused for'));
    expect(
      git(root, <String>['status', '--porcelain']),
      isNot(contains('.dart_tool')),
    );
  });

  // 首轮的规则是 `fushi[-_].+`：这些都会被删，盘上还很空也一样。
  test('what nobody of ours made in the temporary directory stays', () async {
    final String clone = '$temp/fushi-review';
    git(tmp.path, <String>['clone', '--quiet', root, '$clone/clone']);
    File('$clone/clone/unsaved').writeAsStringSync('work');
    final List<String> stay = <String>[
      clone,
      for (final String n in <String>[
        'fushi-notes',
        'fushi_scratch',
        'fushi_gal_voice',
        'fushi-local-gate', //
        'fushi-cloud-ABCDEF', 'fushi-ask-review', 'fushi-ask-', 'hbk_ABCDEF',
        'heavy_guest_plan12345', '.org.chromium.Chromium.AbC123', //
        // A date, a number, a word with one, a name: each as long as a random
        // part of the tool that has the prefix.
        'fushi-dump-20261230', 'fushi-dump-261230', 'fushi-ask-my_notes',
        'fushi-analyze-Report12', 'flutter_tools.notes1', 'rph-chrome-261230',
        'rph-chrome-notes1', 'rph-chrome-Backup', 'fushi_greedy_20261230',
        'fushi_greedy_my_notes', 'fushi_greedy_2026_12a', //
      ])
        product('$temp/$n'),
    ];
    final List<String> go = <String>[
      for (final String n in <String>[
        'fushi-ask-${random('ABCDEF')}',
        'rph-chrome-zQIo0Y',
        'fushi_greedy_k3_x9d2a', //
        'fushi-mihon-build-0123456789abcdef0123456789abcdef',
      ])
        product('$temp/$n'),
    ];
    for (final bool own in <bool>[true, false]) {
      await room(ownMachine: own, free: (_) => 0).clean();
      expect(stay.where(there), stay);
      expect(File('$clone/clone/unsaved').readAsStringSync(), 'work');
    }
    expect(go.where(there), isEmpty);
  });

  test('a repository at any depth keeps what holds it', () async {
    final String t = product('$temp/flutter_tools.${random('ABCDEF')}');
    git(tmp.path, <String>['clone', '--quiet', root, '$t/a/b/clone']);
    final String bare = product('$temp/heavy_guest_${random('ABCDEF')}');
    git(tmp.path, <String>['init', '--quiet', '--bare', '$bare/deep/r.git']);
    final String build = product('$root/fushi/build/app');
    git(tmp.path, <String>['clone', '--quiet', root, '$build/somewhere/c']);
    // What CMake cloned for a build is part of it.
    final String cmake = product('$root/fushi/build/windows');
    Directory(
      '$cmake/x64/_deps/libdeflate-src/.git',
    ).createSync(recursive: true);
    private(t);
    private(bare);
    final DiskReport r = (await room(free: (_) => 0).clean())!;
    expect(r.deleted.map((DiskDeleted d) => d.path), <String>[cmake]);
    for (final String p in <String>[t, bare, build]) {
      expect(there(p), isTrue, reason: p);
      expect(
        r.kept.singleWhere((DiskFind f) => f.path == p).keep,
        contains('checkout'),
      );
    }
  });

  // The mailbox of a job handed on (sched_session_queue.dart): a repository, but
  // of that tool and with nothing of its own in it.
  test('only the repository its maker puts there is no reason', () async {
    final String mailbox = product('$temp/fushi-submit-${random('ABCDEF')}');
    git(tmp.path, <String>['init', '--quiet', '--bare', '$mailbox/box.git']);
    final String other = product('$temp/fushi-submit-${random('GHIJKL')}');
    git(tmp.path, <String>['init', '--quiet', '--bare', '$other/box.git']);
    git(tmp.path, <String>['clone', '--quiet', root, '$other/mine']);
    final String deep = product('$temp/fushi-submit-${random('MNOPQR')}');
    git(tmp.path, <String>['init', '--quiet', '--bare', '$deep/a/box.git']);
    final DiskReport r = (await room(free: (_) => 0).clean())!;
    expect(r.deleted.map((DiskDeleted d) => d.path), <String>[mailbox]);
    expect(there(other) && there(deep), isTrue);
  });

  test('made by hand under such a name: stays', () async {
    final String p = product('$temp/flutter_tools.${random('ABCDEF')}');
    Process.runSync('chmod', <String>['755', p]);
    expect((await room(free: (_) => 0).clean())!.deleted, isEmpty);
    expect(there(p), isTrue);
  }, skip: Platform.isWindows ? 'no permissions to go by' : false);

  test('the random part, as each maker writes it', () {
    bool made(TempMaker by, String rest, String os) =>
        tempEntry(<TempMaker, List<String>>{
          by: <String>['x-'],
        }, os: os).hasMatch('x-$rest');
    for (final (TempMaker by, String os, List<String> yes, List<String> no)
        in <(TempMaker, String, List<String>, List<String>)>[
          (
            TempMaker.dart,
            'linux',
            <String>['ABCDEF', 'ZUUROQ'],
            <String>['aBcDeF', 'ABC12D', '261230', 'ABCDEFG', 'Report'],
          ),
          (
            TempMaker.dart,
            'windows',
            <String>[
              '9f3a01bc', '3a01bc7', //
              '0f8fad5b-d9cb-469f-a165-70867728950e',
            ],
            <String>['20261230', '1234567', 'ABCDEF', 'my_notes', 'Report12'],
          ),
          (
            TempMaker.dart,
            'macos',
            <String>['xK3f9Q'],
            <String>[
              '261230',
              'notes1',
              'Backup',
              '2026ab',
              'myWork',
              'V2test',
            ],
          ),
          (
            TempMaker.node,
            'linux',
            <String>['zQIo0Y', 'fg6iCy'],
            <String>['261230', 'notes1', 'Report', '2026ab', 'TODO12'],
          ),
          (
            TempMaker.python,
            'linux',
            <String>['k3_x9d2a', 'a1b2c3d4'],
            <String>[
              '20261230',
              'my_notes',
              'review12',
              '2026_12a',
              'ABCDEFGH',
            ],
          ),
          (
            TempMaker.powershell,
            'windows',
            <String>['0123456789abcdef0123456789abcdef'],
            <String>['0123456789ABCDEF0123456789ABCDEF', '20261230'],
          ),
        ]) {
      for (final String s in yes) {
        expect(made(by, s, os), isTrue, reason: '$by $os $s');
      }
      for (final String s in no) {
        expect(made(by, s, os), isFalse, reason: '$by $os $s');
      }
    }
  });

  test(
    'what was moved here a moment ago is not idle, whatever its times',
    () async {
      final String p = product('$temp/flutter_tools.${random('ABCDEF')}');
      File('$p/deep/data').setLastModifiedSync(DateTime(2020));
      expect(
        (await room(
          now: DateTime.now().add(const Duration(hours: 1)),
        ).clean())!.deleted,
        isEmpty,
      );
      expect(there(p), isTrue);
    },
    skip: Platform.isWindows ? 'times of a directory' : false,
  );

  test('built between the look and the deleting: stays', () async {
    final String p = product('$root/native/a/target');
    int asked = 0;
    OpenPaths? open() {
      if (++asked == 2) {
        File('$p/new')
          ..writeAsStringSync('x')
          ..setLastModifiedSync(later);
      }
      return OpenPaths(const <String>[]);
    }

    final DiskReport r = (await room(openPaths: open).clean())!;
    expect(asked, 2);
    expect(r.deleted, isEmpty);
    expect(there(p), isTrue);
  });

  group('two disks', () {
    // The user's: temporary files on C:, the repository on D:.
    late List<String> builds;
    late List<String> temps;
    DiskVolume? volume(String path) {
      final String p = path.replaceAll(r'\', '/');
      final bool c = p.startsWith(temp) || p.startsWith(heavy.path);
      return DiskVolume(
        id: c ? 'C' : 'D',
        at: c ? r'C:\' : r'D:\',
        free: c
            ? 8 * kGiB + temps.where((String t) => !there(t)).length * 5 * kGiB
            : 900 * kGiB,
        total: 1000 * kGiB,
      );
    }

    setUp(() {
      const Duration idle = Duration(hours: 30);
      builds = <String>[
        product('$root/fushi/build/windows', idle: idle * 2),
        product('$root/fushi/build/app', idle: idle * 2),
        product('$root/native/a/target', idle: idle * 2),
      ];
      temps = <String>[
        product(
          '$temp/flutter_tools.${random('AAAAAA')}',
          idle: idle + const Duration(hours: 2),
        ),
        product(
          '$temp/flutter_tools.${random('BBBBBB')}',
          idle: idle + const Duration(hours: 1),
        ),
        product('$temp/flutter_tools.${random('CCCCCC')}', idle: idle),
      ];
    });

    test(
      'only what is on the short one goes, and no more than it takes',
      () async {
        final DiskReport r = (await room(
          ownMachine: true,
          volume: volume,
        ).clean())!;
        expect(builds.where(there), builds);
        // 8 GB and 5 for each: two make the 16 it is to have.
        expect(r.deleted.map((DiskDeleted d) => d.path), temps.take(2));
        expect(there(temps[2]), isTrue);
        expect(r.shortDisks, <String>{'C'});
        expect(r.summary, contains(r'18.0 GB on C:\'));
        expect(r.summary, contains(r'900.0 GB on D:\'));
      },
    );

    test('a run is refused for its own disks, and told how to go on', () async {
      DiskVolume? full(String p) {
        final DiskVolume v = volume(p)!;
        return DiskVolume(
          id: v.id,
          at: v.at,
          total: v.total,
          free: v.id == 'C' ? 2 * kGiB : v.free,
        );
      }

      Future<String?> ask(DiskVolume? Function(String) v) => HeavyRoom.forRun(
        checkout: root,
        log: (String _) {},
        environment: const <String, String>{},
        room: room(ownMachine: true, volume: v, spare: root),
        background: (DiskRoom _) async {},
      )!.refusal(what: 'flutter test', build: false);
      final String? why = await ask(full);
      expect(why, contains(r'2.0 GB can be written on C:\'));
      expect(why, contains('FUSHI_DISK_FLOOR_GB='));
      expect(why, contains('FUSHI_DISK_ROOM=off'));
      expect(builds.where(there), builds);
      expect(await ask(volume), isNull);
    });
  });

  test('looking deletes nothing and writes nothing', () async {
    final String p = product('$root/native/a/target');
    final DiskRoom r = room(dryRun: true);
    final DiskReport report = (await r.clean())!;
    expect(report.deleted.single.path, p);
    expect(there(p), isTrue);
    expect(heavy.existsSync(), isFalse);
    expect(there('$root/.codex-test'), isFalse);
    final String text = r.describe(report).join('\n');
    expect(text, contains('would delete'));
    expect(text, contains(p));
  });

  test('stays: tracked, not ignored, just written, about to be used', () async {
    final String tracked = product('$root/native/a/target');
    git(root, <String>['add', '-f', 'native/a/target/deep/data']);
    commit(root);
    product('$root/native/a/target/more');
    final String plain = product('$root/native/fushidicts/build-check');
    final String fresh = product(
      '$root/native/b/target',
      idle: const Duration(hours: 2),
    );
    // git writes this name in quotes unless told not to.
    final String quoted = product('$root/native/e/target');
    File('$quoted/日本語').writeAsStringSync('x');
    git(root, <String>['add', '-f', 'native/e/target/日本語']);
    commit(root);
    final DiskReport r = (await room().clean())!;
    expect(r.deleted, isEmpty);
    expect(<String>[tracked, plain, fresh, quoted].every(there), isTrue);
    final Map<String, String?> why = <String, String?>{
      for (final DiskFind f in r.kept) f.path: f.keep,
    };
    expect(why[tracked], contains('tracks'));
    expect(why[plain], contains('does not ignore'));
    expect(why[fresh], contains('2 h ago'));

    final String next = product('$root/native/c/target');
    final DiskReport s = (await room(spare: root).clean())!;
    expect(s.deleted, isEmpty);
    expect(there(next), isTrue);
  });

  test('stays: what a process has open', () async {
    final String p = product('$root/native/a/target');
    final RandomAccessFile open = File('$p/deep/data').openSync();
    try {
      expect((await room().clean())!.deleted, isEmpty);
      expect(File('$p/deep/data').lengthSync(), _mib);
    } finally {
      open.closeSync();
    }
    expect((await room().clean())!.deleted, hasLength(1));
  });

  test('stays: a checkout a heavy run holds', () async {
    final String p = product('$root/native/a/target');
    final File lock = File('$root/.codex-test/heavy/worktree.lock')
      ..createSync(recursive: true);
    // Another process: a lock never keeps its own process out.
    final Process holder = await Process.start('python3', <String>[
      '-c',
      'import fcntl,sys\n'
          'f=open(sys.argv[1],"a"); fcntl.lockf(f,fcntl.LOCK_EX)\n'
          'print("held",flush=True); sys.stdin.read()',
      lock.path,
    ]);
    await holder.stdout.transform(utf8.decoder).first;
    final DiskReport r = (await room().clean())!;
    expect(r.deleted, isEmpty);
    expect(r.kept.single.keep, contains('a heavy run holds it'));
    expect(there(p), isTrue);
    await holder.stdin.close();
    await holder.exitCode;
    expect((await room().clean())!.deleted, hasLength(1));
  }, skip: Platform.isWindows ? 'fcntl' : false);

  // 一项做不成不拖累别的，也不需要「写得进去」才能删。
  test('a checkout nothing can be written in stops no other', () async {
    final List<String> wts = <String>['${tmp.path}/a', '${tmp.path}/z'];
    for (final String wt in wts) {
      git(root, <String>['worktree', 'add', '--quiet', '--detach', wt]);
    }
    final String cannot = product('${wts.first}/native/a/target');
    final List<String> can = <String>[
      product('${wts.last}/native/a/target'),
      product('$temp/flutter_tools.${random('ABCDEF')}'),
    ];
    // Its lock is there and cannot be opened, whoever this runs as.
    Directory(
      '${wts.first}/.codex-test/heavy/worktree.lock',
    ).createSync(recursive: true);
    final DiskReport r = (await room(free: (_) => 0).clean())!;
    expect(can.where(there), isEmpty);
    expect(there(cannot), isTrue);
    expect(r.deleted, hasLength(2));
    expect(r.notes.join(), contains(cannot));
    expect(
      File('${heavy.path}/disk-room/log.txt').readAsStringSync(),
      contains('could not delete $cannot'),
    );
  });

  test('without a place for its own lock, log and state: goes on', () async {
    final String p = product('$root/native/a/target');
    heavy.createSync();
    File('${heavy.path}/disk-room').writeAsStringSync('');
    final DiskReport r = (await room().clean())!;
    expect(there(p), isFalse);
    expect(r.notes.single, contains('without the lock'));
  });

  /// What a full ext4 refuses, where none can be mounted: every new directory,
  /// and with [names] a longer name in one there is as well.
  Future<T> onFullDisk<T>(Future<T> Function() body, {bool names = false}) =>
      IOOverrides.runZoned(
        body,
        createDirectory: (String path) =>
            _FullDirectory(Zone.root.run(() => Directory(path)), names: names),
      );

  for (final bool names in <bool>[false, true]) {
    test('nothing on the way to a deletion needs room'
        '${names ? ', not even for a name' : ''}', () async {
      final String wt = '${tmp.path}/wt';
      git(root, <String>['worktree', 'add', '--quiet', '--detach', wt]);
      // One that never had a heavy run, and one that had.
      File('$wt/.codex-test/heavy/worktree.lock').createSync(recursive: true);
      final List<String> go = <String>[
        product('$root/native/a/target'),
        product('$wt/fushi/build/app'),
        product('$temp/flutter_tools.${random('ABCDEF')}'),
      ];
      final DiskReport r = (await onFullDisk(
        () => room(free: (_) => 0).clean(),
        names: names,
      ))!;
      expect(go.where(there), isEmpty);
      expect(r.deleted, hasLength(3));
      expect(there('$root/.codex-test'), isFalse);
      expect(r.notes.join(), isNot(contains('could not delete')));
    }, skip: names && Platform.isWindows ? 'another errno' : false);
  }

  group('a real disk', () {
    late SmallDisk disk;
    void onDisk(SmallDisk Function(String at) make) {
      final String at = '${tmp.path}/disk';
      disk = make(at);
      addTearDown(disk.unmount);
      root = '$at/repo';
      temp = '$at/tmp';
      heavy = Directory('$at/heavy');
      Directory(temp).createSync();
      makeRepo(root);
    }

    SmallDisk memory(String at) => SmallDisk.memory(at, kib: 20 << 10);
    SmallDisk ext4(String at) => SmallDisk.ext4(at, mib: 48);
    final Matcher noRoom = throwsA(
      isA<FileSystemException>().having(
        (FileSystemException e) => e.osError?.errorCode,
        'errno',
        28,
      ),
    );

    test('with nothing left to write: makes room all the same', () async {
      onDisk(memory);
      final List<String> go = <String>[
        product('$root/native/a/target', bytes: 5 * _mib),
        product('$temp/flutter_tools.${random('ABCDEF')}', bytes: 3 * _mib),
      ];
      disk.fill();
      expect(volumeAt(root)!.free, 0);
      expect(() => File('$root/x').writeAsStringSync('x'), noRoom);
      final DiskReport r = (await room(volume: volumeAt).clean())!;
      expect(go.where(there), isEmpty);
      expect(r.bytes, 8 * _mib);
      expect(volumeAt(root)!.free, greaterThan(7 * _mib));
      expect(r.notes, isEmpty);
    }, skip: Platform.isLinux ? smallDiskSkip : 'mounts: Linux only');

    test('not one more file can be made', () async {
      onDisk((String at) => SmallDisk.memory(at, kib: 20 << 10, files: 400));
      final List<String> go = <String>[
        product('$root/native/a/target'),
        product('$temp/flutter_tools.${random('ABCDEF')}'),
      ];
      final Directory many = Directory('${disk.path}/many')..createSync();
      try {
        for (int i = 0; ; i++) {
          File('${many.path}/$i').createSync();
        }
      } on FileSystemException {
        // As many as go.
      }
      expect(volumeAt(root)!.freeFiles, 0);
      // Not by their own time: the disk is short, of files alone.
      final DiskReport r = (await room(
        volume: volumeAt,
        now: DateTime.now().add(const Duration(days: 2)),
      ).clean())!;
      expect(r.before.single.free, greaterThan(10 * _mib));
      expect(r.short, isTrue);
      expect(go.where(there), isEmpty);
    }, skip: Platform.isLinux ? smallDiskSkip : 'mounts: Linux only');

    // Here a new directory takes a block, which on a full one there is not: the
    // checkout with only a build to delete is the one that has to work.
    for (final (String what, bool ran, bool named) in <(String, bool, bool)>[
      ('a heavy run was there', true, true),
      ('none ever was: its lock cannot be made', false, true),
      ('no name fits in where the build is', true, false),
      ('neither a lock nor a name', false, false),
    ]) {
      test('ext4 with not a block left, $what', () async {
        onDisk(ext4);
        if (ran) {
          File(
            '$root/.codex-test/heavy/worktree.lock',
          ).createSync(recursive: true);
        }
        final String p = product('$root/native/a/target', bytes: 12 * _mib);
        if (!named) {
          // The block of its directory: 4096, less 12 and 12 for `.` and `..`,
          // 12 for its checksum and 16 for `target`; 240 for each of these.
          for (int i = 0; i < 16; i++) {
            File('$root/native/a/${'$i'.padLeft(232, 'x')}').createSync();
          }
          File('$root/native/a/${'y' * 184}').createSync();
        }
        disk.fill();
        expect(volumeAt(root)!.free, 0);
        expect(() => Directory('$root/x').createSync(), noRoom);
        if (!named) {
          expect(
            () => Directory(p).renameSync('$root/native/a/${'z' * 23}'),
            noRoom,
          );
        }
        expect(
          await HeavyRoom.forRun(
            checkout: root,
            log: (String _) {},
            environment: const <String, String>{},
            room: room(volume: volumeAt),
          )!.refusal(what: 'flutter test', build: false),
          isNull,
        );
        expect(there(p), isFalse);
        expect(volumeAt(root)!.free, greaterThan(10 * _mib));
        expect(git(root, <String>['fsck']), isEmpty);
      }, skip: Platform.isLinux ? ext4DiskSkip : 'mounts: Linux only');
    }

    // `heavy.dart ... > <the same disk>/x.log 2>&1`: what it says before there is
    // room is lost, not the cleanup, nor what it says after.
    test('ext4 with not a block left, and its own log on it', () async {
      onDisk(ext4);
      final String p = product('$root/native/a/target', bytes: 12 * _mib);
      final File log = File('${disk.path}/x.log')..createSync();
      disk.fill();
      final int code = await runInto(log.path, <String>[
        sdkDartExecutable(),
        File('test/helpers/disk_room_child.dart').absolute.path,
        root,
        temp,
        heavy.path,
        tmp.path,
      ]);
      expect(there(p), isFalse);
      final String said = log.readAsStringSync();
      expect(code, 0, reason: said);
      expect(said, isNot(contains('before')));
      expect(said, contains('cargo-target'));
      expect(said, contains('starts, out\nstarts, err\n'));
      expect(volumeAt(root)!.free, greaterThan(10 * _mib));
    }, skip: Platform.isLinux ? ext4DiskSkip : 'mounts: Linux only');

    test('a worktree on a read-only one stops no other', () async {
      final String at = '${tmp.path}/disk';
      disk = memory(at);
      addTearDown(disk.unmount);
      git(root, <String>['worktree', 'add', '--quiet', '--detach', '$at/wt']);
      final String cannot = product('$at/wt/native/a/target');
      final String can = product('$root/native/a/target');
      disk.readOnly();
      final DiskReport r = (await room().clean())!;
      expect(r.deleted.map((DiskDeleted d) => d.path), <String>[can]);
      expect(there(cannot), isTrue);
      expect(r.notes.single, contains(cannot));
    }, skip: Platform.isLinux ? smallDiskSkip : 'mounts: Linux only');
  });

  // 先腾地方，再写第一样东西：盘满时 SDK 条目写不进去，重活在那里就结束了，永远轮不到清理。
  test('a heavy run makes room before it writes anything', () {
    final String heavy = File('tool/heavy.dart').readAsStringSync();
    final int clear = heavy.indexOf('await room?.clear();');
    final int sdk = heavy.indexOf('await ensureCheckoutSdk(');
    expect(clear, greaterThan(0));
    expect(sdk, greaterThan(clear));
    expect(heavy.indexOf('await room?.refusal(', sdk), greaterThan(sdk));
  });

  test('a link is not followed, wherever it is', () async {
    final String precious = product('${tmp.path}/precious');
    // The product itself, a directory on the way to it, and one inside it.
    Directory('$root/native/a').createSync(recursive: true);
    Link('$root/native/a/target').createSync(precious);
    product('${tmp.path}/elsewhere/target');
    Link('$root/native/b').createSync('${tmp.path}/elsewhere');
    final String real = product('$root/native/c/target');
    Link('$real/inside').createSync(precious);
    Link('$temp/flutter_tools.LINKED').createSync(precious);
    final DiskReport r = (await room().clean())!;
    expect(r.deleted.map((DiskDeleted d) => d.path), <String>[real]);
    expect(there(real), isFalse);
    expect(File('$precious/deep/data').lengthSync(), _mib);
    expect(there('${tmp.path}/elsewhere/target'), isTrue);
    expect(Link('$root/native/a/target').existsSync(), isTrue);
  });

  test('a checkout is never deleted, whatever it is called', () async {
    final String a = product('$temp/fushi-something');
    Directory('$a/.git').createSync();
    final String b = '$temp/fushi_worktree';
    git(root, <String>['worktree', 'add', '--quiet', '--detach', b]);
    File('$b/unsaved').writeAsStringSync('work');
    final String holds = '$temp/flutter_tools.WITHIN';
    git(root, <String>[
      'worktree', 'add', '--quiet', '--detach', '$holds/deeper/wt', //
    ]);
    final DiskReport r = (await room(free: (_) => 0).clean())!;
    expect(r.deleted, isEmpty);
    expect(<String>[a, b, holds].every(there), isTrue);
    expect(File('$b/unsaved').existsSync(), isTrue);
  });

  // The real ones, where they only say something: the off switch deletes nothing,
  // and what there is to say of an empty directory is little.
  for (final (String tool, List<String> args) in <(String, List<String>)>[
    ('disk_room.dart', <String>['clean']),
    ('heavy.dart', <String>['--stats']),
  ]) {
    test('$tool: a full disk under its output does not end it', () async {
      expect(
        await runInto(
          '/dev/full',
          <String>[
            sdkDartExecutable(),
            File('tool/$tool').absolute.path,
            ...args,
          ],
          environment: <String, String>{
            'FUSHI_DISK_ROOM': 'off',
            'FUSHI_HEAVY_DIR': heavy.path,
          },
        ),
        0,
      );
    }, skip: Platform.isLinux ? false : '/dev/full: Linux only');
  }

  test(
    'short of space: the longest unused first, and no more than it takes',
    () async {
      final List<String> p = <String>[
        product('$root/native/a/target', idle: const Duration(hours: 40)),
        product('$root/native/b/target', idle: const Duration(hours: 30)),
        product('$root/native/c/target', idle: const Duration(hours: 5)),
        product('$root/native/d/target', idle: const Duration(minutes: 20)),
      ];
      const DiskLevels levels = DiskLevels(low: 10 * _mib, target: 12 * _mib);
      int free(String _) =>
          9 * _mib + p.where((String d) => !there(d)).length * _mib;
      // Enough: none is due by its own time.
      expect(
        (await room(free: (_) => 11 * _mib, levels: levels).clean())!.deleted,
        isEmpty,
      );
      final DiskReport own = (await room(
        free: free,
        levels: levels,
        ownMachine: true,
        dryRun: true,
      ).clean())!;
      expect(own.deleted.map((DiskDeleted d) => d.path), p.take(2));

      // 9 free, 12 wanted: three, not the one in use twenty minutes ago.
      final DiskReport r = (await room(free: free, levels: levels).clean())!;
      expect(r.short, isTrue);
      expect(r.deleted.map((DiskDeleted d) => d.path), p.take(3));
      expect(r.deleted.first.why, contains('short'));
      expect(there(p[3]), isTrue);
      expect(r.after.single.free, 12 * _mib);
    },
  );

  test('what a cleanup that was killed had moved aside goes', () async {
    // This checkout's .gitignore does not know the name: older than it.
    final List<String> go = <String>[
      product('$root/native/a/fushi-disk-room-99-0.deleting'),
      product('$root/fushi/build/fushi-disk-room-99-1.deleting'),
      product('$root/fushi-disk-room-99-2.deleting'),
      product('$temp/fushi-disk-room-99-0.deleting'),
    ];
    final String tracked = product(
      '$root/native/b/fushi-disk-room-99-0.deleting',
    );
    git(root, <String>['add', tracked]);
    final List<String> stay = <String>[
      tracked,
      product('$root/native/a/fushi-disk-room-notes'),
      product('$root/native/a/fushi-disk-room-2026-12'),
      product('$root/native/a/fushi-disk-room-old.deleting'),
      product('$temp/fushi-disk-room-notes'),
    ];
    await room().clean();
    expect(go.where(there), isEmpty);
    expect(stay.where(there), stay);
  });

  // 旧检出的 .gitignore 不认识这个名字：清理被杀后，下一条重活的 `git add -A`（快照、结果缓存）
  // 会把整个残留写进对象库。
  test('git ignores what a killed cleanup leaves, in every worktree', () async {
    final String wt = '${tmp.path}/wt';
    git(root, <String>['worktree', 'add', '--quiet', '--detach', wt]);
    final File exclude = File('$root/.git/info/exclude')
      ..createSync(recursive: true)
      ..writeAsStringSync('mine');
    for (int i = 0; i < 2; i++) {
      final String p = product('$wt/native/a/target');
      await room().clean();
      expect(there(p), isFalse);
    }
    expect(exclude.readAsStringSync(), 'mine\n$kAsidePattern\n');
    for (final String at in <String>[root, wt]) {
      product('$at/native/a/${asideName(1, 0)}');
      expect(git(at, <String>['add', '-A', '--dry-run']), isEmpty);
    }
  });

  test('what the environment names is not reached into', () async {
    git(tmp.path, <String>['init', '--quiet', 'cloud/seed']);
    final File pack = File(
      '${tmp.path}/cloud/seed/.git/objects/pack/tmp_pack_AbC123',
    )..createSync(recursive: true);
    expect((await room().clean())!.deleted, isEmpty);
    expect(pack.existsSync(), isTrue);
    final DiskReport r = (await room(
      repositories: <String>['${tmp.path}/cloud/seed'],
    ).clean())!;
    expect(r.deleted.single.what, 'git-leftovers');
    expect(pack.existsSync(), isFalse);
  });

  test('git leftovers of an hour ago go, others stay', () async {
    final String pack = '$root/.git/objects/pack';
    final File old = File('$pack/tmp_pack_AbC123')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(_mib, 1));
    final File fresh = File('$pack/tmp_pack_Fr3sh0')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(later.subtract(const Duration(minutes: 5)));
    final File real = File('$pack/pack-1.pack')..writeAsStringSync('x');
    final DiskReport r = (await room().clean())!;
    expect(r.deleted.single.what, 'git-leftovers');
    expect(r.deleted.single.path, endsWith('objects: pack/tmp_pack_AbC123'));
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync() && real.existsSync(), isTrue);
  });

  group('before a heavy run', () {
    final List<String> said = <String>[];
    int swept = 0;
    setUp(() {
      said.clear();
      swept = 0;
    });
    Future<String?> ask(
      DiskRoom r, {
      bool build = false,
      Map<String, String> env = const <String, String>{},
    }) async {
      final HeavyRoom? h = HeavyRoom.forRun(
        checkout: root,
        log: said.add,
        environment: env,
        room: r,
        background: (DiskRoom _) async => swept++,
      );
      // As heavy.dart: once before it writes, once before it starts.
      await h?.clear();
      return h?.refusal(what: 'flutter test x_test.dart', build: build);
    }

    test(
      'with room: at once, and idle things are looked for now and then',
      () async {
        expect(await ask(room()), isNull);
        expect(swept, 1);
        await room(now: DateTime.now()).clean();
        expect(await ask(room()), isNull);
        expect(swept, 1);
        expect(said, isEmpty);
      },
    );

    test('short: cleaned up first, then it runs', () async {
      final String p = product('$root/native/a/target');
      expect(
        await ask(room(free: (_) => there(p) ? 2 * kGiB : 20 * kGiB)),
        isNull,
      );
      expect(there(p), isFalse);
      expect(said.last, contains('cargo-target'));
    });

    test('still short: not started, and says what takes the room', () async {
      final String p = product(
        '$root/native/a/target',
        idle: const Duration(minutes: 1),
        bytes: 60 * _mib,
      );
      final String? why = await ask(room(free: (_) => 2 * kGiB));
      expect(why, contains('NOT STARTED'));
      expect(why, contains('2.0 GB can be written'));
      expect(why, contains('flutter test x_test.dart needs 3.0 GB'));
      expect(why, contains(p));
      expect(why, contains('written 1 min ago'));
      expect(there(p), isTrue);
      // A build writes more; a test may start with as much.
      expect(await ask(room(free: (_) => 4 * kGiB)), isNull);
      expect(await ask(room(free: (_) => 4 * kGiB), build: true), isNotNull);
    });

    test('off, in CI and inside another run: nothing', () async {
      for (final Map<String, String> env in <Map<String, String>>[
        <String, String>{'FUSHI_DISK_ROOM': 'off'},
        <String, String>{'CI': 'true'},
        <String, String>{'FUSHI_HEAVY_LEASE': '1'},
      ]) {
        expect(await ask(room(free: (_) => 0), env: env), isNull);
      }
      expect(heavy.existsSync(), isFalse);
    });
  });

  test('levels and the free space of this disk', () {
    final DiskLevels l = DiskLevels.of(<String, String>{
      'FUSHI_DISK_LOW_GB': '30',
      'FUSHI_DISK_FLOOR_GB': '1.5',
    });
    expect(l.low, 30 * kGiB);
    expect(l.target, 30 * kGiB);
    expect(l.floor, 1.5 * kGiB);
    expect(freeBytesAt('$temp/not/there/yet'), greaterThan(0));
    expect(volumeAt(temp)!.id, volumeAt('$temp/not/there/yet')!.id);

    // Of files as of bytes, in proportion.
    bool lacks(int freeFiles, int? totalFiles) => const DiskLevels().lacks(
      DiskVolume(
        id: 'x',
        at: '/',
        free: 100 * kGiB,
        total: 500 * kGiB,
        freeFiles: freeFiles,
        totalFiles: totalFiles,
      ),
      (DiskLevels l) => l.floor,
    );
    expect(lacks(3 * kGiB ~/ kFileBytes - 1, 1 << 24), isTrue);
    expect(lacks(3 * kGiB ~/ kFileBytes, 1 << 24), isFalse);
    expect(lacks(200, 1000), isFalse);

    // 2 GB in memory never has 3 free.
    final DiskLevels small = const DiskLevels().on(2 * kGiB);
    expect(small.floor, 256 * _mib);
    expect(small.low, kGiB);
    expect(const DiskLevels().on(500 * kGiB).target, 16 * kGiB);
  });

  test('which disk a line of df names', () {
    const String head =
        'Filesystem 1024-blocks Used Available Capacity Mounted on\n';
    DiskVolume? df(String line) => parseDf('$head$line\n');
    final DiskVolume v = df('/dev/vda 264212084 62172780 10227408 86% /')!;
    expect(v.id, '/dev/vda');
    expect(v.free, 10227408 * 1024);
    expect(v.total, 264212084 * 1024);
    expect(df('/dev/vda 264212084 62172780 10227408 86% /home/a b')!.id, v.id);
    final Set<String> memory = <String>{
      df('tmpfs 100 1 99 1% /tmp')!.id,
      df('tmpfs 100 1 99 1% /dev/shm')!.id,
    };
    expect(memory, hasLength(2));
    expect(df('map auto home 0 0 0 100% /System/Volumes/Data/home')!.free, 0);
    expect(parseDf('df: x'), isNull);

    const String bytes = '${head}x 1000 1 999 1% /';
    DiskVolume files(String line) => parseDf(bytes, files: '$head$line\n')!;
    final DiskVolume some = files('x 1677 1325 352 8% /');
    expect(
      (some.free, some.freeFiles, some.totalFiles),
      (999 << 10, 352, 1677),
    );
    expect(some.left, '1 MB');
    expect(files('x 1677 1677 0 100% /').left, '1 MB and only 0 files');
    // No limit: btrfs, and a drive of Windows seen from Linux.
    expect(files('x 0 0 0 - /').freeFiles, isNull);
    expect(files('x 999 -999001 1000000 - /').freeFiles, isNull);
    expect(files('x 999 0 1000000 1% /').freeFiles, isNull);
  });

  test('a machine is only thrown away when something says so', () {
    bool session(Map<String, String> env) => DiskRoom.isSessionMachine(env);
    expect(session(<String, String>{'CLAUDE_CODE_REMOTE': 'true'}), isTrue);
    // tool/cloud_units/env.sh sets it wherever it is read.
    final Map<String, String> env = <String, String>{'FUSHI_CLOUD_BASE': temp};
    expect(session(env), isFalse);
    File('$temp/${DiskRoom.kDisposableMark}').writeAsStringSync('');
    expect(session(env), isTrue);
    expect(session(const <String, String>{}), isFalse);
  });
}

// Contract of tool/dist_test/worker_cache.sh: what worker_prepare.sh makes is
// kept per content key, so two runs taking turns on one worker checkout batch
// by batch (worker_slot.sh `yield`) do not rebuild each other's native
// libraries on every turn. The script runs for real (bash) on a throwaway git
// checkout, with a fake build that counts how often it runs.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;

const String _cacheScript = 'tool/dist_test/worker_cache.sh';

/// How many entries the script keeps follows the free disk; the tests pin it,
/// whatever disk they run on.
const Map<String, String> _tightDisk = <String, String>{
  'DIST_CACHE_ROOMY_GB': '999999999',
};
const Map<String, String> _roomyDisk = <String, String>{
  'DIST_CACHE_ROOMY_GB': '0',
};
const String _crate = 'fushi_demo';
const String _plat = 'macos';
final String _keyA = 'a' * 40;
final String _keyB = '${'b' * 40}+raw_sql';
final String _keyC = 'c' * 40;
final String _keyD = 'd' * 40;

void main() {
  late Directory home;
  late String bash;
  late String script;
  late String checkout;
  late String state;
  late File builds;

  /// A git checkout with the dist state directory, as a worker slot has.
  String makeCheckout(String name) {
    final String dir = '${home.path.replaceAll(r'\', '/')}/$name';
    Directory(dir).createSync();
    final ProcessResult init = Process.runSync('git', <String>[
      'init',
      '-q',
      dir,
    ]);
    expect(init.exitCode, 0, reason: '${init.stderr}');
    Directory('$dir/.git/fushi-dist').createSync(recursive: true);
    return dir;
  }

  setUp(() {
    bash = resolveBash();
    script = File(_cacheScript).absolute.path.replaceAll(r'\', '/');
    home = Directory.systemTemp.createTempSync('dist_cache_');
    checkout = makeCheckout('work');
    state = '.git/fushi-dist';
    builds = File('${home.path}/builds');
  });

  tearDown(() => home.deleteSync(recursive: true));

  /// The fake build: one line in [builds] per run, then the library set
  /// (one file holding the key it was built for) in prebuilt/<plat>.
  List<String> build(String key) => <String>[
    'bash',
    '-c',
    r'echo "$2" >> "$1" && mkdir -p "native/$3/prebuilt/$4" && '
        r'echo "$2" > "native/$3/prebuilt/$4/lib"',
    'build',
    builds.path.replaceAll(r'\', '/'),
    key,
    _crate,
    _plat,
  ];

  ProcessResult native(
    String key, {
    String peer = '',
    String? dir,
    Map<String, String> disk = _tightDisk,
  }) => Process.runSync(
    bash,
    <String>[script, 'native', state, _crate, key, _plat, peer, ...build(key)],
    workingDirectory: dir ?? checkout,
    environment: disk,
  );

  List<String> built() =>
      builds.existsSync() ? builds.readAsLinesSync() : <String>[];
  String inPlace([String? dir]) => File(
    '${dir ?? checkout}/native/$_crate/prebuilt/$_plat/lib',
  ).readAsStringSync().trim();
  String pointer() => File(
    '$checkout/.git/fushi-dist/native-$_crate.key',
  ).readAsStringSync().trim();

  void ok(ProcessResult r) =>
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');

  test('runs taking turns A, B, A build each key once', () {
    ok(native(_keyA));
    ok(native(_keyB));
    expect(inPlace(), _keyB);
    final ProcessResult back = native(_keyA);
    ok(back);
    expect(built(), <String>[_keyA, _keyB]);
    expect(inPlace(), _keyA);
    expect(pointer(), _keyA);
    expect('${back.stdout}', contains("from this checkout's cache"));
    ok(native(_keyB));
    expect(built(), <String>[_keyA, _keyB]);
    expect(inPlace(), _keyB);
  });

  test('the same key again leaves the library set alone', () {
    ok(native(_keyA));
    final ProcessResult again = native(_keyA);
    ok(again);
    expect(built(), <String>[_keyA]);
    expect('${again.stdout}', contains('unchanged'));
  });

  test('a set prepared before the cache existed is kept under its key', () {
    // A worker prepared by the single-stamp worker_prepare.sh: the library
    // set and its stamp, nothing cached.
    Directory(
      '$checkout/native/$_crate/prebuilt/$_plat',
    ).createSync(recursive: true);
    File(
      '$checkout/native/$_crate/prebuilt/$_plat/lib',
    ).writeAsStringSync(_keyA);
    File(
      '$checkout/.git/fushi-dist/native-$_crate.key',
    ).writeAsStringSync('$_keyA\n');
    ok(native(_keyA));
    ok(native(_keyB));
    ok(native(_keyA));
    expect(built(), <String>[_keyB]);
    expect(inPlace(), _keyA);
  });

  test('only the most recently used keys are kept', () {
    ok(native(_keyA));
    ok(native(_keyB));
    ok(native(_keyC));
    ok(native(_keyA)); // A used again: B is now the least recently used
    ok(native(_keyD));
    expect(built(), <String>[_keyA, _keyB, _keyC, _keyD]);
    final List<String> kept =
        Directory('$checkout/.git/fushi-dist/native/$_crate')
            .listSync()
            .map(
              (FileSystemEntity e) =>
                  e.uri.pathSegments.lastWhere((String s) => s.isNotEmpty),
            )
            .toList()
          ..sort();
    expect(kept, <String>[_keyA, _keyC, _keyD]);
    ok(native(_keyB));
    expect(built(), <String>[_keyA, _keyB, _keyC, _keyD, _keyB]);
  });

  test('a worker with plenty of free disk keeps more keys', () {
    for (final String key in <String>[_keyA, _keyB, _keyC, _keyD, _keyA]) {
      ok(native(key, disk: _roomyDisk));
    }
    expect(built(), <String>[_keyA, _keyB, _keyC, _keyD]);
  });

  test('a secondary slot copies the peer slot\'s set instead of building', () {
    final String peer = makeCheckout('peer');
    ok(native(_keyA, dir: peer));
    ok(native(_keyB, dir: peer)); // A now only in the peer's cache
    expect(built(), <String>[_keyA, _keyB]);
    final ProcessResult r = native(_keyA, peer: peer);
    ok(r);
    expect('${r.stdout}', contains('copy native/$_crate'));
    ok(native(_keyB, peer: peer));
    expect(built(), <String>[_keyA, _keyB]);
    expect(inPlace(), _keyB);
    // Seeded sets are kept here too: back to A needs no peer.
    ok(native(_keyA));
    expect(inPlace(), _keyA);
    expect(built(), <String>[_keyA, _keyB]);
  });

  test('what was compiled here is marked, what a peer had is not: a cloud '
      'machine leaves the others only the former (BUG-6902)', () {
    bool marked(String key) => File(
      '$checkout/.git/fushi-dist/native-built/$_crate/$key',
    ).existsSync();
    final String peer = '${home.path}/marked-peer';
    final File theirs = File('$peer/.git/fushi-dist/native/$_crate/$_keyB/lib')
      ..createSync(recursive: true);
    theirs.writeAsStringSync(_keyB);
    ok(native(_keyA, peer: peer));
    ok(native(_keyB, peer: peer));
    expect(built(), <String>[_keyA]);
    expect((marked(_keyA), marked(_keyB)), (true, false));
    // Back and forth changes nothing about it.
    ok(native(_keyA, peer: peer));
    ok(native(_keyB));
    expect((marked(_keyA), marked(_keyB)), (true, false));
    // Gone here, and now from a peer.
    Directory(
      '$checkout/.git/fushi-dist/native/$_crate/$_keyA',
    ).deleteSync(recursive: true);
    File('$peer/.git/fushi-dist/native/$_crate/$_keyA/lib')
      ..createSync(recursive: true)
      ..writeAsStringSync(_keyA);
    ok(native(_keyA, peer: peer));
    expect(built(), <String>[_keyA]);
    expect(marked(_keyA), isFalse);
  });

  test('a failed build leaves no pointer and nothing cached', () {
    ok(native(_keyA));
    final ProcessResult r = Process.runSync(
      bash,
      <String>[
        script,
        'native',
        state,
        _crate,
        _keyB,
        _plat,
        '',
        'bash',
        '-c',
        'exit 7',
      ],
      workingDirectory: checkout,
      environment: _tightDisk,
    );
    expect(r.exitCode, 7);
    expect(
      File('$checkout/.git/fushi-dist/native-$_crate.key').existsSync(),
      isFalse,
    );
    expect(
      Directory('$checkout/.git/fushi-dist/native/$_crate/$_keyB').existsSync(),
      isFalse,
    );
    // A is still cached and comes back without a build.
    ok(native(_keyA));
    expect(built(), <String>[_keyA]);
  });

  test('native-restore says whether this checkout has the key', () {
    ProcessResult restore(String key) => Process.runSync(
      bash,
      <String>[script, 'native-restore', state, _crate, key, _plat],
      workingDirectory: checkout,
      environment: _tightDisk,
    );
    expect(restore(_keyA).exitCode, 1);
    ok(native(_keyA));
    ok(native(_keyB));
    ok(restore(_keyA));
    expect(inPlace(), _keyA);
    expect(pointer(), _keyA);
  });

  test('the dependency warm-up runs once per key, A, B, A', () {
    final File runs = File('${home.path}/warm');
    ProcessResult warm(String key) => Process.runSync(
      bash,
      <String>[
        script,
        'warm',
        state,
        key,
        'bash',
        '-c',
        r'echo "$2" >> "$1"',
        'warm',
        runs.path.replaceAll(r'\', '/'),
        key,
      ],
      workingDirectory: checkout,
      environment: _tightDisk,
    );
    ok(warm(_keyA));
    ok(warm(_keyB));
    final ProcessResult back = warm(_keyA);
    ok(back);
    expect('${back.stdout}', contains('already warm'));
    expect(runs.readAsLinesSync(), <String>[_keyA, _keyB]);
  });

  test('a failed warm-up is not remembered', () {
    ProcessResult warm(String command) => Process.runSync(
      bash,
      <String>[script, 'warm', state, _keyA, 'bash', '-c', command],
      workingDirectory: checkout,
      environment: _tightDisk,
    );
    expect(warm('exit 3').exitCode, 3);
    final ProcessResult again = warm('echo ran');
    ok(again);
    expect('${again.stdout}', contains('ran'));
  });

  test('flutter-caches keeps the most recently used Flutter build caches '
      'and nothing else is touched', () {
    final String app = '$checkout/fushi';
    final String fb = '$app/.dart_tool/flutter_build';
    final String tc = '$app/build/test_cache/build';
    Directory(fb).createSync(recursive: true);
    Directory(tc).createSync(recursive: true);
    String hash(int i) => i.toRadixString(16).padLeft(32, '0');
    final DateTime base = DateTime(2026, 10, 1);
    // flutter_build/<hash>/ entries 0..9: entry i last used on day i -- by
    // a file inside it; the directory's own mtime says nothing (a rebuild
    // rewrites files in place), so it is set backwards here.
    for (int i = 0; i < 10; i++) {
      final Directory e = Directory('$fb/${hash(i)}')..createSync();
      File('${e.path}/app.dill')
        ..writeAsStringSync('x')
        ..setLastModifiedSync(base.add(Duration(days: i)));
    }
    for (int i = 0; i < 10; i++) {
      ok(
        Process.runSync(bash, <String>[
          '-c',
          r'touch -t "$1" "$2"',
          'touch',
          '202609${(30 - i).toString().padLeft(2, '0')}0000',
          '$fb/${hash(i)}',
        ]),
      );
    }
    // Not an entry: Flutter's registrant next to them, however old.
    File('$fb/dart_plugin_registrant.dart')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(base);
    for (int i = 0; i < 5; i++) {
      File('$tc/${hash(i)}.cache.dill.track.dill')
        ..writeAsStringSync('x')
        ..setLastModifiedSync(base.add(Duration(days: i)));
    }
    File('$tc/other.txt')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(base);

    ok(
      Process.runSync(
        bash,
        <String>[script, 'flutter-caches', 'fushi'],
        workingDirectory: checkout,
        environment: _tightDisk,
      ),
    );
    List<String> names(String dir) =>
        Directory(dir)
            .listSync()
            .map(
              (FileSystemEntity e) =>
                  e.path.replaceAll(r'\', '/').split('/').last,
            )
            .toList()
          ..sort();
    expect(names(fb), <String>[
      for (int i = 4; i < 10; i++) hash(i),
      'dart_plugin_registrant.dart',
    ]);
    expect(names(tc), <String>[
      for (int i = 2; i < 5; i++) '${hash(i)}.cache.dill.track.dill',
      'other.txt',
    ]);
  });

  test('flutter-caches: an entry that cannot be removed now (in use) is a '
      'warning, never a failed prepare', () {
    final String fb = '$checkout/fushi/.dart_tool/flutter_build';
    String hash(int i) => i.toRadixString(16).padLeft(32, '0');
    for (int i = 0; i < 8; i++) {
      File('$fb/${hash(i)}/app.dill')
        ..createSync(recursive: true)
        ..setLastModifiedSync(DateTime(2026, 10, 1).add(Duration(days: i)));
    }
    // An `rm` that fails on entry 0 the way Windows does when a leftover
    // flutter_tester holds a file in it.
    final String bin = '${home.path.replaceAll(r'\', '/')}/bin';
    File('$bin/rm')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'case "\$*" in *${hash(0)}*) '
        'echo "rm: cannot remove: Device or resource busy" >&2; exit 1 ;; esac\n'
        'exec /bin/rm "\$@"\n',
      );
    final ProcessResult r = Process.runSync(
      bash,
      <String>[
        '-c',
        r'chmod +x "$1/rm"; PATH="$(cd "$1" && pwd):$PATH"; shift; exec bash "$@"',
        'run',
        bin,
        script,
        'flutter-caches',
        'fushi',
      ],
      workingDirectory: checkout,
      environment: _tightDisk,
    );
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect('${r.stderr}', contains('warning: could not remove'));
    expect(
      Directory(fb)
          .listSync()
          .map(
            (FileSystemEntity e) =>
                e.path.replaceAll(r'\', '/').split('/').last,
          )
          .toSet(),
      <String>{hash(0), for (int i = 2; i < 8; i++) hash(i)},
    );
  });

  // BUG-6402.
  group('sweep', () {
    String hash(int i) => i.toRadixString(16).padLeft(32, '0');
    String key(int i) => i.toRadixString(16).padLeft(40, '0');
    late String homeDir;
    late String clones;

    setUp(() {
      homeDir = home.path.replaceAll(r'\', '/');
      clones = '$homeDir/clones';
    });

    /// A file at [path], it and the directories above it up to [entry] last
    /// written [days] ago.
    void aged(String path, String entry, int days) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
      ok(
        Process.runSync(bash, <String>[
          '-c',
          r'find "$1" -exec touch -d "@$(( $(date +%s) - $2 * 86400 ))" {} + 2>/dev/null ||'
              r' find "$1" -exec touch -t "$(date -v-"$2"d +%Y%m%d%H%M)" {} +',
          'aged',
          entry,
          '$days',
        ]),
      );
    }

    void sweep() => ok(
      Process.runSync(
        bash,
        <String>[script, 'sweep', checkout],
        environment: <String, String>{
          'HOME': homeDir,
          'DIST_CHROME_CLONES': clones,
        },
      ),
    );

    test('goes: what nothing used for two days; stays: the most recently '
        'used entry of each cache, and what was used since', () {
      final String fb = '$checkout/fushi/.dart_tool/flutter_build';
      final String tc = '$checkout/fushi/build/test_cache/build';
      final String native = '$checkout/$state/native';
      for (final (int i, int days) in <(int, int)>[(1, 9), (2, 3), (3, 1)]) {
        aged('$fb/${hash(i)}/app.dill', '$fb/${hash(i)}', days);
        aged(
          '$native/crate_a/${key(i)}/lib',
          '$native/crate_a/${key(i)}',
          days,
        );
        final String k = '$tc/${hash(i)}.cache.dill.track.dill';
        aged(k, k, days);
      }
      // A cache nothing used for long keeps its newest entry.
      for (final (int i, int days) in <(int, int)>[(1, 30), (2, 20)]) {
        aged(
          '$native/crate_b/${key(i)}/lib',
          '$native/crate_b/${key(i)}',
          days,
        );
        aged(
          '$checkout/$state/pub-warm/${key(i)}',
          '$checkout/$state/pub-warm/${key(i)}',
          days,
        );
      }
      aged('$checkout/native/old/target/x', '$checkout/native/old/target', 5);
      aged('$checkout/native/new/target/a', '$checkout/native/new/target', 5);
      File('$checkout/native/new/target/b').writeAsStringSync('x');
      aged('$checkout/native/old/src/lib.rs', '$checkout/native/old/src', 90);
      aged('$clones/code_sign_clone.old/x', '$clones/code_sign_clone.old', 3);
      aged('$clones/code_sign_clone.new/x', '$clones/code_sign_clone.new', 1);
      aged('$clones/other/x', '$clones/other', 30);

      sweep();
      List<String> names(String dir) => <String>[
        for (final FileSystemEntity e in Directory(dir).listSync())
          e.path.replaceAll(r'\', '/').split('/').last,
      ]..sort();
      expect(names(fb), <String>[hash(3)]);
      expect(names(tc), <String>['${hash(3)}.cache.dill.track.dill']);
      expect(names('$native/crate_a'), <String>[key(3)]);
      expect(names('$native/crate_b'), <String>[key(2)]);
      expect(names('$checkout/$state/pub-warm'), <String>[key(2)]);
      expect(names('$checkout/native/old'), <String>['src']);
      expect(names('$checkout/native/new/target'), <String>['a', 'b']);
      expect(names(clones), <String>['code_sign_clone.new', 'other']);
      expect(
        Directory('$homeDir/.fushi-dist-sweep.lock').existsSync(),
        isFalse,
      );
    });

    test('a checkout something works on is left alone', () {
      final String old = '$checkout/native/old/target';
      aged('$old/x', old, 5);
      final File holder = File('$checkout/$state/holder');
      // The sweep's own shell: a pid that is alive while it looks.
      ok(
        Process.runSync(
          bash,
          <String>[
            '-c',
            r'echo "$$ 0 run" > "$1"; bash "$2" sweep "$3"',
            'live',
            holder.path.replaceAll(r'\', '/'),
            script,
            checkout,
          ],
          environment: <String, String>{
            'HOME': homeDir,
            'DIST_CHROME_CLONES': clones,
          },
        ),
      );
      expect(Directory(old).existsSync(), isTrue);
      holder.deleteSync();
      sweep();
      expect(Directory(old).existsSync(), isFalse);
    });
  });

  test('bundles: a bundle of other assets is made anew, one of these is '
      'kept', () {
    final String assets = '$checkout/fushi/build/unit_test_assets';
    final File manifest = File('$assets/AssetManifest.bin');
    final File other = File(
      '$checkout/packages/p/build/unit_test_assets/AssetManifest.bin',
    );
    void write(String path, [String text = '1']) => File('$checkout/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
    void git(List<String> args) => ok(
      Process.runSync('git', <String>[
        '-c',
        'core.autocrlf=false',
        ...args,
      ], workingDirectory: checkout),
    );

    /// What a prepare does to bundles made for the snapshot before.
    bool kept() {
      for (final File f in <File>[manifest, other]) {
        f
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('m');
      }
      git(<String>['add', '-A']);
      ok(
        Process.runSync(bash, <String>[
          script,
          'bundles',
          state,
        ], workingDirectory: checkout),
      );
      expect(other.existsSync(), manifest.existsSync());
      return manifest.existsSync();
    }

    write('.gitignore', 'build/\n');
    write('pubspec.lock');
    write('fushi/pubspec.yaml');
    write('fushi/assets/a.txt');
    write('fushi/assets/b.txt');
    write('fushi/lib/a.dart');
    write('packages/p/pubspec.yaml');
    expect(kept(), isFalse, reason: 'nobody knows what it was made of');
    expect(kept(), isTrue);
    // flutter_tools sees these by itself, or they are in no bundle.
    write('fushi/assets/a.txt', '2');
    write('fushi/test/new_test.dart');
    write('docs/note.md');
    expect(kept(), isTrue);
    File('$checkout/fushi/assets/b.txt').deleteSync();
    expect(kept(), isFalse, reason: 'a file is gone');
    write('packages/p/pubspec.yaml', '2');
    expect(kept(), isFalse, reason: 'what a dependency declares');
    write('pubspec.lock', '2');
    expect(kept(), isFalse, reason: 'another version of a package');
    expect(kept(), isTrue);
  });

  test('worker_prepare.sh has them made anew before anything uses one', () {
    final String prepare = File(
      'tool/dist_test/worker_prepare.sh',
    ).readAsStringSync();
    final int at = prepare.indexOf(r'worker_cache.sh" bundles "$state"');
    expect(at, greaterThan(prepare.indexOf('git checkout -q')));
    expect(at, lessThan(prepare.indexOf('flutter test --no-pub test/')));
  });

  test('keys and names are checked before anything is touched', () {
    for (final List<String> args in <List<String>>[
      <String>['native', state, _crate, '../x', _plat, '', 'true'],
      <String>['native', state, '../x', _keyA, _plat, '', 'true'],
      <String>['native', state, _crate, _keyA, 'a/b', '', 'true'],
      <String>['warm', state, 'nothex', 'true'],
      <String>['nope'],
    ]) {
      final ProcessResult r = Process.runSync(
        bash,
        <String>[script, ...args],
        workingDirectory: checkout,
        environment: _tightDisk,
      );
      expect(r.exitCode, 2, reason: args.join(' '));
    }
    expect(Directory('$checkout/native').existsSync(), isFalse);
  });
}

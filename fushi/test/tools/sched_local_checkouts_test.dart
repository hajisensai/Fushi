// tests-for-changes: fushi/tool/sched/sched_local_checkouts.dart
// tests-for-changes: fushi/tool/sched/sched_checkout_records.dart
// The checkouts of this machine's own for local test batches: which one a
// batch gets, when one has to be got ready, and above all what may be
// deleted -- never a directory the pool did not make, nor anything a link in
// one points to.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_checkout_records.dart';
import '../../tool/sched/sched_local_checkouts.dart';
import '../../tool/sched/sched_local_runner.dart';

class _Executor implements SchedLocalExecutor {
  _Executor(this.root);
  final String root;
  @override
  Future<String?> prepare(
    void Function(String line) log, {
    Duration? lockWaitMax,
  }) async => null;
  @override
  SchedLocalBatch start(SchedLocalBatchRequest request) =>
      throw UnimplementedError();
}

const String _a = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const String _b = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void main() {
  late Directory tmp;
  late String pool;
  late DateTime now;
  final List<String> made = <String>[];
  final List<String> prepared = <String>[];
  final List<String> said = <String>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sched_checkouts_');
    pool = '${tmp.path.replaceAll(r'\', '/')}/pool';
    now = DateTime(2026, 12, 25);
    made.clear();
    prepared.clear();
    said.clear();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  SchedLocalCheckouts checkouts(
    String commit, {
    int most = 2,
    int? freeGb = 500,
    bool Function(String root)? breaks,
  }) => SchedLocalCheckouts(
    pool: Directory(pool),
    commit: commit,
    // Another commit of the same tree.
    tree: commit[0],
    most: most,
    executor: _Executor.new,
    make: (String root) async {
      if (Directory('$root/.git').existsSync()) return;
      made.add(root.split('/').last);
      Directory('$root/.git').createSync(recursive: true);
    },
    prepare:
        (
          String root, {
          required String commit,
          required Map<String, String> environment,
          required void Function(Future<void> Function() stop) running,
          required void Function(String line) log,
        }) async {
          prepared.add('${root.split('/').last}@${commit[0]}');
          if (breaks?.call(root) ?? false) {
            throw const SchedCheckoutError('no pub get');
          }
        },
    clean: (String root) async => !File('$root/litter').existsSync(),
    freeGb: (_) async => freeGb,
    now: () => now,
  );

  Future<SchedLocalCheckout?> take(
    SchedLocalCheckouts c, {
    bool ready = false,
  }) async {
    final ({SchedLocalCheckout checkout, SchedLocalExecutor executor})? got =
        await c.take(
          environment: const <String, String>{},
          running: (_) {},
          log: said.add,
          onlyReady: ready,
        );
    return got?.checkout;
  }

  Map<String, Object?> record(int n) =>
      jsonDecode(File('$pool/$n.json').readAsStringSync())
          as Map<String, Object?>;

  test('batches at the same time get one each, up to the most there may be; '
      'the next one gets a used one, ready as it is', () async {
    final SchedLocalCheckout first = (await take(checkouts(_a)))!;
    final SchedLocalCheckout second = (await take(checkouts(_a)))!;
    expect(<String>{first.root, second.root}, <String>{'$pool/0', '$pool/1'});
    expect(await take(checkouts(_a)), isNull, reason: 'both are in use');
    first.release();
    final SchedLocalCheckout again = (await take(checkouts(_a)))!;
    expect(again.root, first.root);
    expect(prepared, <String>['0@a', '1@a'], reason: 'ready: not prepared');
    again.release();
    // One ready, or nothing.
    expect(await take(checkouts(_b), ready: true), isNull);
    final SchedLocalCheckout ready = (await take(checkouts(_a), ready: true))!;
    expect(ready.root, first.root);
    ready.release();
    expect(prepared, hasLength(2));
    second.release();
  });

  test('one ready for the commit goes first, then the last used, and a new '
      'one is only made when none is free', () async {
    final SchedLocalCheckout zero = (await take(checkouts(_a, most: 3)))!;
    final SchedLocalCheckout one = (await take(checkouts(_b, most: 3)))!;
    zero.release();
    one.release();
    now = now.add(const Duration(minutes: 1));
    (await take(checkouts(_b, most: 3)))!.release();
    expect(prepared, <String>['0@a', '1@b']);
    (await take(checkouts('c' * 40, most: 3)))!.release();
    expect(prepared.last, '1@c', reason: 'the last used one');
    expect(made, <String>['0', '1']);
  });

  test('a preparation that fails leaves it not ready, and free; after '
      '$kSchedCheckoutFailures in a row it is made anew', () async {
    final SchedLocalCheckouts bad = checkouts(_a, most: 1, breaks: (_) => true);
    for (int i = 0; i < kSchedCheckoutFailures; i++) {
      await expectLater(take(bad), throwsA(isA<SchedCheckoutError>()));
      expect(record(0)['tree'], isNull);
    }
    expect(made, <String>['0']);
    File('$pool/0/broken').writeAsStringSync('');
    (await take(checkouts(_a, most: 1)))!.release();
    expect(made, <String>['0', '0']);
    expect(File('$pool/0/broken').existsSync(), isFalse);
    expect(record(0)['tree'], 'a');
    expect(record(0)['failed'], 0);
  });

  test('one whose files a test left changed is got ready again, one of '
      'another commit with the same tree is not', () async {
    (await take(checkouts(_a)))!.release();
    (await take(checkouts('a1${_a.substring(2)}')))!.release();
    expect(prepared, <String>['0@a']);
    File('$pool/0/litter').writeAsStringSync('');
    (await take(checkouts(_a)))!.release();
    expect(prepared, <String>['0@a', '0@a']);
    // Its directory gone, its record left.
    Directory('$pool/0').deleteSync(recursive: true);
    (await take(checkouts(_a)))!.release();
    expect(made, <String>['0', '0']);
  });

  test('none is made on a full disk; one that is there is used', () async {
    (await take(checkouts(_a)))!.release();
    final SchedLocalCheckouts full = checkouts(
      _b,
      freeGb: kSchedCheckoutMinFreeGb - 1,
    );
    final SchedLocalCheckout got = (await take(full))!;
    expect(await take(full), isNull);
    expect(said.last, contains('GB free'));
    got.release();
    expect(made, <String>['0']);
  });

  group('only what the pool made is used or deleted:', () {
    test(
      'a directory without a record is left alone, its number too',
      () async {
        File('$pool/0/mine.txt')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('not yours');
        final SchedLocalCheckout got = (await take(checkouts(_a)))!;
        expect(got.root, '$pool/1');
        got.release();
        now = now.add(kSchedCheckoutIdle * 2);
        await checkouts(_a).sweep(said.add);
        expect(File('$pool/0/mine.txt').readAsStringSync(), 'not yours');
        expect(Directory('$pool/1').existsSync(), isFalse);
      },
    );

    test('nor one whose record names another path', () async {
      (await take(checkouts(_a)))!.release();
      final Map<String, Object?> r = record(0)..['root'] = '$pool/7';
      File('$pool/0.json').writeAsStringSync(jsonEncode(r));
      now = now.add(kSchedCheckoutIdle * 2);
      await checkouts(_a).sweep(said.add);
      expect(Directory('$pool/0/.git').existsSync(), isTrue);
      final SchedLocalCheckout got = (await take(checkouts(_a)))!;
      expect(got.root, '$pool/1');
      got.release();
    });

    test('nor a link put in its place, and what links in one point to '
        'stays', () async {
      final File outside = File('${tmp.path}/outside/keep.txt')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('keep');
      // A junction on Windows, as a pub plugin link in a checkout is.
      Future<void> link(String at, String to) async {
        if (Platform.isWindows) {
          final ProcessResult r = await Process.run('cmd', <String>[
            '/c',
            'mklink',
            '/J',
            at.replaceAll('/', r'\'),
            to.replaceAll('/', r'\'),
          ]);
          expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
        } else {
          Link(at).createSync(to);
        }
      }

      final SchedLocalCheckout zero = (await take(checkouts(_a)))!;
      final SchedLocalCheckout one = (await take(checkouts(_a)))!;
      zero.release();
      one.release();
      await link('$pool/0/plugin', outside.parent.path);
      // Git's objects are read-only.
      final File object = File('$pool/0/.git/object')..writeAsStringSync('x');
      if (Platform.isWindows) {
        await Process.run('attrib', <String>['+R', object.path]);
      }
      Directory('$pool/1').deleteSync(recursive: true);
      await link('$pool/1', outside.parent.path);
      now = now.add(kSchedCheckoutIdle * 2);
      await checkouts(_a).sweep(said.add);
      expect(Directory('$pool/0').existsSync(), isFalse, reason: '$said');
      expect(outside.readAsStringSync(), 'keep');
      expect(
        FileSystemEntity.typeSync('$pool/1', followLinks: false),
        FileSystemEntityType.link,
      );
    });

    test('one in use or used lately stays; one past the most there may be '
        'goes', () async {
      final SchedLocalCheckout zero = (await take(checkouts(_a)))!;
      final SchedLocalCheckout one = (await take(checkouts(_a)))!;
      one.release();
      await checkouts(_a, most: 1).sweep(said.add);
      expect(Directory('$pool/1').existsSync(), isFalse);
      now = now.add(kSchedCheckoutIdle * 2);
      await checkouts(_a).sweep(said.add);
      expect(Directory('$pool/0').existsSync(), isTrue, reason: 'in use');
      zero.release();
      (await take(checkouts(_a)))!.release();
      await checkouts(_a).sweep(said.add);
      expect(Directory('$pool/0').existsSync(), isTrue, reason: 'just used');
    });
  });

  test('a made checkout has the objects of its repository without a copy, '
      'uncommitted snapshot included', () async {
    final String repo = '${tmp.path.replaceAll(r'\', '/')}/repo';
    Directory(repo).createSync();
    String git(String root, List<String> args) {
      final ProcessResult r = Process.runSync('git', <String>[
        '-C',
        root,
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@example.invalid',
        ...args,
      ]);
      expect(r.exitCode, 0, reason: '$args: ${r.stderr}');
      return '${r.stdout}'.trim();
    }

    git(repo, <String>['init', '-q']);
    File('$repo/f.txt').writeAsStringSync('one');
    git(repo, <String>['add', 'f.txt']);
    git(repo, <String>['commit', '-qm', 'one']);
    // A commit no ref names, as a snapshot is.
    File('$repo/f.txt').writeAsStringSync('two');
    git(repo, <String>['add', 'f.txt']);
    final String snapshot = git(repo, <String>[
      'commit-tree',
      git(repo, <String>['write-tree']),
      '-m',
      'snap',
    ]);
    final String root = '$pool/0';
    Directory(pool).createSync();
    await schedMakeCheckout(repo, root);
    File('$root/.git/index.lock').writeAsStringSync('');
    await schedMakeCheckout(repo, root);
    git(root, <String>['checkout', '-q', '--detach', snapshot]);
    expect(File('$root/f.txt').readAsStringSync(), 'two');
    expect(await schedCheckoutClean(root), isTrue);
    File('$root/new.txt').writeAsStringSync('');
    expect(await schedCheckoutClean(root), isFalse);
    File('$root/new.txt').deleteSync();
    expect(
      git(root, <String>['count-objects']),
      startsWith('0 objects'),
      reason: 'they are the repository\'s',
    );
    expect(
      (await schedCheckoutPool(Directory(pool), repo)).path,
      matches(RegExp(r'/checkouts/[0-9a-f]{8}$')),
    );
  });

  test('how long the next batch waits: nothing for a ready one that is free, '
      'longest when one has to be made', () async {
    final Directory heavy = Directory('${tmp.path}/heavy');
    int wait(int inUse, {String tree = 't'}) =>
        schedCheckoutPrepareMs(heavy, tree: tree, inUse: inUse);
    expect(wait(0), kSchedCheckoutMakeMs);
    final File record = File('${heavy.path}/checkouts/aa/0.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{"root":"x","tree":"t","failed":0,"usedMs":1}');
    expect(wait(0), 0);
    expect(wait(1), kSchedCheckoutMakeMs);
    expect(wait(0, tree: 'u'), kSchedCheckoutPrepareMs);
    record.writeAsStringSync('{');
    expect(wait(0), kSchedCheckoutMakeMs, reason: 'half written');
  });

  test('the free space of a disk is read', () async {
    expect(await schedDiskFreeGb(tmp.path), greaterThanOrEqualTo(0));
  });
}

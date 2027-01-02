// tool/git_transfer.dart 与 disk/git_leftovers.dart：带超时的 git 传输被中途结束时不留半截包、
// 检出仍是旧的可用版本；seed 更新只取最新一个提交。真 git，远端是本机 HTTP 上的
// `git upload-pack`，可以让它把响应送到一半就停住。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../../tool/disk/git_leftovers.dart';
import '../../tool/disk/open_paths.dart';
import '../../tool/git_transfer.dart';
import '../../tool/test_flow/git_bash.dart'
    show findGitBash, kGitBashUnavailableReason;
import '../../tool/test_flow/step_processes.dart';
import '../helpers/real_until.dart';
import '../helpers/sdk_dart_executable.dart';
import '../helpers/small_disk.dart';

/// Serves [repo] over smart HTTP. [stallAfter]: a response longer than that
/// stops there and stays open.
class _Remote {
  _Remote(this.repo);

  final String repo;
  int? stallAfter;
  final Completer<void> stalled = Completer<void>();
  late final HttpServer _server;
  String get url => 'http://127.0.0.1:${_server.port}/r.git';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((HttpRequest q) => unawaited(_answer(q)));
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest q) async {
    final bool refs = q.uri.path.endsWith('/info/refs');
    final List<List<int>> body = await q.toList();
    List<int> asked = <int>[for (final List<int> b in body) ...b];
    if (q.headers.value('content-encoding') == 'gzip') {
      asked = gzip.decode(asked);
    }
    final Process p = await Process.start(
      'git',
      <String>[
        'upload-pack',
        '--stateless-rpc',
        if (refs) '--advertise-refs',
        repo,
      ],
      environment: <String, String>{
        'GIT_PROTOCOL': q.headers.value('git-protocol') ?? '',
      },
    );
    p.stdin.add(asked);
    unawaited(p.stdin.close());
    unawaited(p.stderr.drain<void>());
    final BytesBuilder out = BytesBuilder();
    if (refs) out.add(ascii.encode('001e# service=git-upload-pack\n0000'));
    await p.stdout.forEach(out.add);
    final Uint8List bytes = out.takeBytes();
    q.response
      ..bufferOutput = false
      ..headers.contentType = ContentType(
        'application',
        'x-git-upload-pack-${refs ? 'advertisement' : 'result'}',
      );
    final int? stop = stallAfter;
    try {
      if (!refs && stop != null && bytes.length > stop) {
        q.response.add(Uint8List.sublistView(bytes, 0, stop));
        await q.response.flush();
        if (!stalled.isCompleted) stalled.complete();
        return;
      }
      q.response.add(bytes);
      await q.response.close();
    } on Object {
      // The other end was killed.
    }
  }
}

/// 每条都有自己的远端、seed 和被杀掉的 git，合在一个文件里要两分多钟。
enum GitTransferPart {
  /// 取新提交：取到一半断开、两个同时取。
  fetch,

  /// 写工作树文件时断开或写不全。
  files,
}

/// 取新提交：取到一半断开、两个同时取。
void main() => gitTransferTests(GitTransferPart.fetch);

void gitTransferTests(GitTransferPart part) {
  final String? bash = findGitBash();
  final Object? bashSkip = bash == null ? kGitBashUnavailableReason : null;
  late Directory tmp;
  late String origin;
  late String seed;
  late _Remote remote;
  final Random random = Random(7);
  final String fetch = File('../tool/git_fetch_commit.sh').absolute.path;

  String git(String at, List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>['-C', at, ...args]);
    expect(r.exitCode, 0, reason: 'git $args: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  /// [git] for what talks to [remote]: that is served by this isolate, which
  /// a synchronous run would stop.
  Future<void> gitReach(String at, List<String> args) async {
    final ProcessResult r = await Process.run('git', <String>[
      '-C', at, ...args, //
    ]);
    expect(r.exitCode, 0, reason: 'git $args: ${r.stderr}');
  }

  void write(String name, {int kib = 600}) => File('$origin/$name')
    ..createSync(recursive: true)
    ..writeAsBytesSync(
      List<int>.generate(kib << 10, (_) => random.nextInt(256)),
    );

  void commit(String name) {
    write(name);
    git(origin, <String>['add', '--all']);
    git(origin, <String>[
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@example.invalid',
      '-c',
      'commit.gpgsign=false',
      'commit',
      '--quiet',
      '-m',
      name,
    ]);
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_git_transfer_');
    origin = '${tmp.path}/origin';
    seed = '${tmp.path}/seed';
    Directory(origin).createSync();
    git(origin, <String>['init', '--quiet', '--initial-branch=develop']);
    commit('one');
    commit('two');
    remote = _Remote(origin);
    await remote.start();
    await gitReach(tmp.path, <String>[
      'clone', '--quiet', '--depth=1', remote.url, seed, //
    ]);
    // Few objects are unpacked as they come; a real update is a pack.
    git(seed, <String>['config', 'fetch.unpackLimit', '1']);
  });
  tearDown(() async {
    await remote.close();
    tmp.deleteSync(recursive: true);
  });

  List<FileSystemEntity> left() => gitUnfinished(gitObjects(seed)!);

  Future<String?> update([Duration limit = const Duration(minutes: 1)]) =>
      updateDeployedCheckout(
        seed,
        limit: limit,
        fetch: fetch,
        stale: Duration.zero,
      );

  /// The seed is at origin's newest commit, with nothing left over.
  void there() {
    final String head = git(origin, <String>['rev-parse', 'HEAD']);
    expect(git(seed, <String>['rev-parse', 'HEAD']), head);
    expect(git(seed, <String>['rev-parse', 'origin/develop']), head);
    expect(git(seed, <String>['status', '--porcelain']), isEmpty);
    expect(
      git(seed, <String>['for-each-ref', 'refs/fushi/update/to']),
      isEmpty,
    );
  }

  Future<void> fetchOnly() async {
    final ProcessResult r = await Process.run(bash!, <String>[
      fetch, 'origin', 'refs/heads/develop', //
    ], workingDirectory: seed);
    expect(
      r.exitCode,
      0,
      reason: 'bash=$bash\nstdout:\n${r.stdout}\nstderr:\n${r.stderr}',
    );
  }

  if (part == GitTransferPart.fetch) {
    test('a seed gets its newest commit and nothing of the history', () async {
      commit('three');
      commit('four');
      expect(await update(const Duration(minutes: 1)), isNull);
      final String head = git(origin, <String>['rev-parse', 'HEAD']);
      expect(git(seed, <String>['rev-parse', 'HEAD']), head);
      expect(git(seed, <String>['rev-parse', 'origin/develop']), head);
      expect(git(seed, <String>['symbolic-ref', '--short', 'HEAD']), 'develop');
      expect(File('$seed/four').existsSync(), isTrue);
      expect(git(seed, <String>['status', '--porcelain']), isEmpty);
      expect(git(seed, <String>['rev-list', '--count', 'HEAD']), '1');
      for (final String old in <String>['HEAD~1', 'HEAD~3']) {
        final String sha = git(origin, <String>['rev-parse', old]);
        expect(
          Process.runSync('git', <String>[
            '-C',
            seed,
            'cat-file',
            '-e',
            sha,
          ]).exitCode,
          isNot(0),
          reason: '$old was fetched',
        );
      }
      // Again, with nothing new, and once more after that.
      expect(await update(const Duration(minutes: 1)), isNull);
      commit('five');
      expect(await update(const Duration(minutes: 1)), isNull);
      expect(File('$seed/five').existsSync(), isTrue);
    }, skip: bashSkip);

    test(
      'one that is cut off leaves nothing, and the old seed works',
      () async {
        final String before = git(seed, <String>['rev-parse', 'HEAD']);
        commit('three');
        remote.stallAfter = 300 << 10;
        // Left by the ones before this was fixed.
        final File old = File('${gitObjects(seed)!}/pack/tmp_pack_0ld1ZZ')
          ..writeAsBytesSync(List<int>.filled(4096, 1));
        final String? why = await update(const Duration(seconds: 4));
        expect(remote.stalled.isCompleted, isTrue);
        expect(why, contains('more than 4s'));
        expect(why, contains('deleted the'));
        expect(left(), isEmpty);
        expect(old.existsSync(), isFalse);
        expect(git(seed, <String>['rev-parse', 'HEAD']), before);
        expect(git(seed, <String>['status', '--porcelain']), isEmpty);
        expect(
          git(seed, <String>['rev-parse', '--is-shallow-repository']),
          'true',
        );
        git(seed, <String>['fsck', '--no-dangling']);
        // And the next one, with a remote that answers, gets there.
        remote.stallAfter = null;
        expect(await update(const Duration(minutes: 1)), isNull);
        expect(File('$seed/three').existsSync(), isTrue);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: bashSkip,
    );

    test('the defect: git itself leaves what it had received', () async {
      commit('three');
      remote.stallAfter = 300 << 10;
      final Process p = await Process.start('git', <String>[
        '-C',
        seed,
        '-c',
        'fetch.unpackLimit=1',
        'fetch',
        '--quiet',
        'origin',
        'develop',
      ]);
      await remote.stalled.future;
      await untilReal(() => left().isNotEmpty, what: 'what it has received');
      if (Platform.isLinux) {
        // While it is at work the file is its own, however old it looks.
        final GitSweep s = sweepGitLeftovers(
          gitObjects(seed)!,
          before: DateTime.now().add(const Duration(days: 1)),
        );
        expect(s.paths, isEmpty);
      }
      p.kill(ProcessSignal.sigkill);
      await p.exitCode;
      // What was there before a transfer is not that one's to delete: a repack,
      // say, has closed a file it goes on with.
      final Set<String> before = unfinishedBefore(seed);
      expect(before, isNotEmpty);
      expect((await sweepEndedTransfer(seed, before: before)).bytes, 0);
      expect(left(), isNotEmpty);
      expect(
        (await sweepEndedTransfer(seed, before: const <String>{})).bytes,
        greaterThan(0),
      );
      expect(left(), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('what somebody did in the seed is not lost', () async {
      commit('three');
      File('$seed/two').writeAsStringSync('changed here');
      final String before = git(seed, <String>['rev-parse', 'HEAD']);
      // `two` is as it was in the new commit: the change is kept.
      expect(await update(const Duration(minutes: 1)), isNull);
      expect(File('$seed/two').readAsStringSync(), 'changed here');
      commit('two');
      final String now = git(seed, <String>['rev-parse', 'HEAD']);
      expect(now, isNot(before));
      expect(await update(const Duration(minutes: 1)), isNotNull);
      expect(git(seed, <String>['rev-parse', 'HEAD']), now);
      expect(File('$seed/two').readAsStringSync(), 'changed here');

      git(seed, <String>['checkout', '--quiet', '--', 'two']);
      File('$seed/mine').writeAsStringSync('x');
      git(seed, <String>['add', 'mine']);
      git(seed, <String>[
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@example.invalid',
        '-c',
        'commit.gpgsign=false',
        'commit',
        '--quiet',
        '-m',
        'mine',
      ]);
      expect(
        await update(const Duration(minutes: 1)),
        contains('commits of its own'),
      );
      expect(File('$seed/mine').existsSync(), isTrue);
    }, skip: bashSkip);

    // 首轮的判据是 `origin/develop == HEAD`：取完、还没 reset 时断一次，就永远报 commits of its own。
    test(
      'ended after the fetch, before the files: the next one gets there',
      () async {
        commit('three');
        await fetchOnly();
        expect(
          git(seed, <String>['rev-parse', 'origin/develop']),
          isNot(git(seed, <String>['rev-parse', 'HEAD'])),
        );
        expect(await update(), isNull);
        there();
        // As well when another one came meanwhile.
        commit('four');
        await fetchOnly();
        commit('five');
        expect(await update(), isNull);
        there();
      },
      skip: bashSkip,
    );

    test(
      'stopped by a changed file: once that is back, the next one gets there',
      () async {
        commit('two');
        File('$seed/two').writeAsStringSync('changed here');
        expect(await update(), isNotNull);
        expect(await update(), isNot(contains('commits of its own')));
        expect(File('$seed/two').readAsStringSync(), 'changed here');
        git(seed, <String>['checkout', '--quiet', '--', 'two']);
        commit('three');
        expect(await update(), isNull);
        there();
      },
      skip: bashSkip,
    );

    test('ended after the files, before that was noted', () async {
      final String old = git(seed, <String>['rev-parse', 'HEAD']);
      commit('three');
      await fetchOnly();
      final String tip = git(seed, <String>['rev-parse', 'FETCH_HEAD']);
      git(seed, <String>['update-ref', 'refs/fushi/update/from', old]);
      git(seed, <String>['update-ref', 'refs/fushi/update/to', tip]);
      git(seed, <String>['reset', '--quiet', '--keep', tip]);
      git(seed, <String>['update-ref', 'refs/remotes/origin/develop', old]);
      commit('four');
      expect(await update(), isNull);
      there();
    }, skip: bashSkip);
  }

  if (part == GitTransferPart.files) {
    group('ended while the files were being written', () {
      late String old;
      late List<int> was;
      setUp(() async {
        commit('gone');
        commit('kept');
        await gitReach(seed, <String>[
          'fetch', '--quiet', '--depth=1', 'origin', 'develop', //
        ]);
        git(seed, <String>['reset', '--quiet', '--hard', 'FETCH_HEAD']);
        old = git(seed, <String>['rev-parse', 'HEAD']);
        was = File('$seed/two').readAsBytesSync();
        git(origin, <String>['rm', '--quiet', 'gone']);
        commit('two');
        commit('new');
        commit('kept');
        await fetchOnly();
        git(seed, <String>['update-ref', 'refs/fushi/update/from', old]);
        git(seed, <String>['update-ref', 'refs/fushi/update/to', 'FETCH_HEAD']);
        // One file deleted, one new, one half-written; `kept` not reached; the
        // index still locked.
        File('$seed/gone').deleteSync();
        File('$origin/new').copySync('$seed/new');
        File('$seed/two').writeAsBytesSync(
          File('$origin/two').readAsBytesSync().sublist(0, 70000),
        );
        File('$seed/.git/index.lock').writeAsStringSync('');
        File('$seed/.git/shallow.lock').writeAsStringSync('');
      });

      test('the next one gets there', () async {
        expect(await update(), isNull);
        there();
        expect(
          File('$seed/two').readAsBytesSync(),
          File('$origin/two').readAsBytesSync(),
        );
        expect(File('$seed/gone').existsSync(), isFalse);
      });

      test('with no connection it is the old one again', () async {
        await remote.close();
        expect(await update(), contains('fatal'));
        expect(git(seed, <String>['rev-parse', 'HEAD']), old);
        expect(git(seed, <String>['status', '--porcelain']), isEmpty);
        expect(File('$seed/two').readAsBytesSync(), was);
        expect(File('$seed/gone').existsSync(), isTrue);
        expect(File('$seed/new').existsSync(), isFalse);
      });

      test('what somebody changed is still theirs', () async {
        File('$seed/kept').writeAsStringSync('changed here');
        File('$seed/mine').writeAsStringSync('x');
        final String? why = await update();
        expect(why, contains("'kept'"));
        expect(File('$seed/kept').readAsStringSync(), 'changed here');
        expect(File('$seed/mine').existsSync(), isTrue);
        git(seed, <String>['checkout', '--quiet', '--', 'kept']);
        File('$seed/mine').deleteSync();
        expect(await update(), isNull);
        there();
      });
    }, skip: bashSkip);

    // `reset --keep` 自己写到一半失败，退出码与「一眼看出不能动」相同；首轮据此当作没动过，
    // 删掉记号，seed 就永远停在新旧混合。
    group(
      'the files could not all be written',
      () {
        late String old;

        /// What the seed has besides git's own, by name.
        Map<String, String> files() => <String, String>{
          for (final FileSystemEntity e in Directory(
            seed,
          ).listSync(recursive: true))
            if (e is File && !e.path.startsWith('$seed/.git/'))
              e.path.substring(seed.length + 1): git(seed, <String>[
                'hash-object', '--no-filters', e.path, //
              ]),
        };

        Future<void> toOrigin() async {
          await gitReach(seed, <String>[
            'fetch', '--quiet', '--depth=1', 'origin', 'develop', //
          ]);
          git(seed, <String>['reset', '--quiet', '--hard', 'FETCH_HEAD']);
          old = git(seed, <String>['rev-parse', 'HEAD']);
        }

        /// The seed is as it was, and says so.
        void asBefore(Map<String, String> was) {
          expect(git(seed, <String>['rev-parse', 'HEAD']), old);
          expect(files(), was);
          expect(
            git(seed, <String>['for-each-ref', 'refs/fushi/update/to']),
            isEmpty,
          );
        }

        test(
          'the disk filled up: put back at once, and there with room',
          () async {
            final String at = '${tmp.path}/disk';
            final SmallDisk disk = SmallDisk.memory(at, kib: 24 << 10);
            addTearDown(disk.unmount);
            const int count = 30;
            for (int i = 0; i < count; i++) {
              write('f/$i', kib: 60);
            }
            write('mine', kib: 1);
            commit('three');
            seed = '$at/seed';
            await gitReach(tmp.path, <String>[
              'clone', '--quiet', '--depth=1', remote.url, seed, //
            ]);
            old = git(seed, <String>['rev-parse', 'HEAD']);
            File('$seed/mine').writeAsStringSync('changed here');
            final Map<String, String> was = files();
            for (int i = 0; i < count; i++) {
              write('f/$i', kib: 120);
            }
            commit('four');
            // All of it arrives, and then there is room for some of the files.
            final File filling = File('${tmp.path}/fetch.sh')
              ..writeAsStringSync(
                'set -e\nbash "$fetch" "\$@"\n'
                'cat /dev/zero > "$at/filler" 2> /dev/null || true\n'
                'truncate --size=-500K "$at/filler"\n',
              );
            final String? why = await updateDeployedCheckout(
              seed,
              limit: const Duration(minutes: 1),
              fetch: filling.path,
              stale: Duration.zero,
            );
            expect(why, contains('unable to write'));
            asBefore(was);
            disk.empty();
            commit('five');
            expect(await update(), isNull);
            expect(File('$seed/mine').readAsStringSync(), 'changed here');
            git(seed, <String>['checkout', '--quiet', '--', 'mine']);
            there();
          },
          skip: Platform.isLinux ? smallDiskSkip : 'mounts: Linux only',
          timeout: const Timeout(Duration(minutes: 2)),
        );

        group('for as long as something is wrong', () {
          late File broken;
          late Map<String, String> was;
          // What git writes files through, fails after the third of them.
          setUp(() async {
            write('a', kib: 1);
            write('b/x', kib: 1);
            write('z1', kib: 1);
            write('z2', kib: 1);
            commit('three');
            await toOrigin();
            broken = File('${tmp.path}/broken');
            final File smudge = File('${tmp.path}/smudge.sh')
              ..writeAsStringSync(
                'if [ -e "${broken.path}" ]; then\n'
                '  echo x >> "${broken.path}"\n'
                '  [ "\$(wc -l < "${broken.path}")" -le 3 ] || exit 1\n'
                'fi\ncat\n',
              );
            git(seed, <String>[
              'config',
              'filter.f.smudge',
              'sh ${smudge.path}',
            ]);
            git(seed, <String>['config', 'filter.f.clean', 'cat']);
            git(seed, <String>['config', 'filter.f.required', 'true']);
            File('$seed/.git/info/attributes')
              ..createSync(recursive: true)
              ..writeAsStringSync('* filter=f\n');
            was = files();
            // A file where a directory was, and the other way round.
            File('$origin/a').deleteSync();
            write('a/x', kib: 1);
            Directory('$origin/b').deleteSync(recursive: true);
            write('b', kib: 1);
            write('z1', kib: 2);
            write('z2', kib: 2);
            commit('two');
          });

          test(
            'it is known to be half-way, and the next one gets there',
            () async {
              broken.createSync();
              final String? why = await update();
              expect(why, contains('could not be put back yet'));
              expect(files(), isNot(was));
              // As often as it takes.
              expect(await update(), contains('could not be put back yet'));
              expect(
                git(seed, <String>['for-each-ref', 'refs/fushi/update/to']),
                isNotEmpty,
              );
              broken.deleteSync();
              commit('four');
              expect(await update(), isNull);
              there();
            },
          );

          test('with no connection it is the old one again', () async {
            broken.createSync();
            expect(await update(), isNotNull);
            broken.deleteSync();
            await remote.close();
            expect(await update(), contains('fatal'));
            asBefore(was);
            expect(git(seed, <String>['status', '--porcelain']), isEmpty);
          });
        });

        test('a file in the way of a new one, empty as it is, stays', () async {
          await toOrigin();
          File('$seed/new').createSync();
          final Map<String, String> was = files();
          commit('new');
          expect(await update(), isNotNull);
          asBefore(was);
          File('$seed/new').deleteSync();
          expect(await update(), isNull);
          there();
        });

        test('where it is cannot be noted: not one file is touched', () async {
          await toOrigin();
          final Map<String, String> was = files();
          commit('two');
          for (final String what in <String>[
            'refs/fushi/update/from.lock',
            'refs/fushi/update/to.lock',
          ]) {
            final File lock = File('$seed/.git/$what')
              ..createSync(recursive: true);
            final String? why = await updateDeployedCheckout(
              seed,
              limit: const Duration(minutes: 1),
              fetch: fetch,
              stale: const Duration(hours: 1),
            );
            expect(why, contains('nothing was changed'), reason: what);
            asBefore(was);
            lock.deleteSync();
          }
          expect(await update(), isNull);
          there();
        });
      },
      skip: Platform.isWindows
          ? 'sh and links as on the cloud machines'
          : false,
    );
  }

  if (part == GitTransferPart.fetch) {
    test(
      'a fetch killed with everything it started: the next one gets there',
      () async {
        commit('three');
        remote.stallAfter = 300 << 10;
        await inStepProcesses((StepProcesses steps) async {
          final Process p = await steps.start(bash!, <String>[
            fetch, 'origin', 'refs/heads/develop', //
          ], workingDirectory: seed);
          await remote.stalled.future;
          await untilReal(
            () => left().isNotEmpty,
            what: 'what it has received',
          );
          // At once, all of its group: a git that is asked to end removes its
          // lock files.
          Process.killPid(-p.pid, ProcessSignal.sigkill);
          await p.exitCode;
          await steps.end(p);
        });
        remote.stallAfter = null;
        expect(await update(), isNull);
        there();
        expect(left(), isEmpty);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: bashSkip,
    );

    // The update was killed, the fetch it had started was not.
    test('while a fetch of the one before is at work: says so', () async {
      commit('three');
      final File lock = File('$seed/.git/shallow.lock')..createSync();
      final String? why = await updateDeployedCheckout(
        seed,
        limit: const Duration(minutes: 1),
        fetch: fetch,
        stale: const Duration(hours: 1),
      );
      expect(why, contains('the update before, which has not ended'));
      expect(why, contains('shallow.lock'));
      lock.deleteSync();
      expect(await update(), isNull);
      there();
    }, skip: bashSkip);

    // Two processes: a lock of a file keeps out others, not the same one.
    test(
      'two at once: both end with it there',
      () async {
        commit('three');
        final List<ProcessResult> both = await Future.wait(
          <Future<ProcessResult>>[
            for (int i = 0; i < 2; i++)
              Process.run(sdkDartExecutable(), <String>[
                File('tool/git_transfer.dart').absolute.path, 'update', seed, //
              ]),
          ],
        );
        for (final ProcessResult r in both) {
          expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
        }
        there();
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: bashSkip,
    );

    test('a commit made here stays, however the last one ended', () async {
      File('$seed/mine').writeAsStringSync('x');
      git(seed, <String>['add', 'mine']);
      git(seed, <String>[
        '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', //
        '-c', 'commit.gpgsign=false', 'commit', '--quiet', '-m', 'mine',
      ]);
      final String mine = git(seed, <String>['rev-parse', 'HEAD']);
      commit('three');
      for (int i = 0; i < 2; i++) {
        expect(await update(), 'it has commits of its own on develop');
        expect(git(seed, <String>['rev-parse', 'HEAD']), mine);
        await fetchOnly();
      }
    }, skip: bashSkip);

    test('a remote that is not there: why, and nothing changes', () async {
      await remote.close();
      final String? why = await update(const Duration(seconds: 30));
      expect(why, contains('fatal'));
      expect(File('$seed/two').existsSync(), isTrue);
    }, skip: bashSkip);

    test('the object directory of a worktree and of a bare repository', () {
      git(origin, <String>[
        'worktree',
        'add',
        '--quiet',
        '--detach',
        '${tmp.path}/wt',
      ]);
      git(tmp.path, <String>['init', '--quiet', '--bare', 'bare.git']);
      expect(gitObjects('${tmp.path}/wt'), gitObjects(origin));
      expect(gitObjects('${tmp.path}/bare.git'), endsWith('/bare.git/objects'));
      expect(gitObjects(tmp.path), isNull);
    });

    test('a path is held by what is open in it, not by its namesake', () {
      final OpenPaths open = OpenPaths(<String>['/a/b/c', '/a/b-x', '/q']);
      expect(open.holds('/a/b'), isTrue);
      expect(open.holds('/a/b/c'), isTrue);
      expect(open.holds('/a/b/c/d'), isFalse);
      expect(open.holds('/a/b-'), isFalse);
      expect(open.holds('/a'), isTrue);
      expect(open.holds('/z'), isFalse);
    });
  }
}

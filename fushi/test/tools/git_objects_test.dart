// tests-for-changes: fushi/tool/** tool/** .claude/**
// 问「本地有没有这个对象」不得落进部分克隆的 promisor 判断
// （BUG-6923）：对象不在时，git 先试着下载，再遍历全部 promisor 包
// 判断它算「没有」还是「答应过会给」，大仓库里一次一分多钟、满 CPU、不出一个字。
//
// 判据是行为而不是耗时：克隆的 origin 配了会留痕的 upload-pack，git 只要按克隆自己的
// 配置去找一个缺的对象就会起它。GIT_NO_LAZY_FETCH 只去掉下载、照样遍历，留不下痕，
// 所以另有一条禁止再用它。
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_remote_cloud.dart' show CloudLink;
import '../../tool/sched/sched_worker_config.dart' show kDistPushStall;
import '../../tool/test_flow/git_objects.dart';
import '../helpers/source_mask.dart';

const String _nowhere = 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef';

void main() {
  late Directory tmp;
  setUp(() {
    // 空格、分号、引号、前后空格：object 目录不经任何分隔符或引号。
    tmp = Directory(
      '${Directory.systemTemp.createTempSync('git_objects_test').path}'
      '/a b;c',
    )..createSync();
  });
  tearDown(() {
    try {
      tmp.parent.deleteSync(recursive: true);
    } on FileSystemException {
      // git 刚退出，文件还被占着（Windows）。
    }
  });

  String gitAt(String at, List<String> args, {Map<String, String>? env}) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: at,
      environment: env,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(
      r.exitCode,
      0,
      reason: 'git ${args.join(' ')}: ${r.stdout}${r.stderr}',
    );
    return '${r.stdout}'.trim();
  }

  /// 在 [at] 里能提交：CI 的机器没有全局身份，克隆出来的也不带源的。
  void identify(String at) {
    gitAt(at, <String>['config', 'user.name', 't']);
    gitAt(at, <String>['config', 'user.email', 't@localhost']);
    gitAt(at, <String>['config', 'commit.gpgsign', 'false']);
  }

  String repo(String name, {bool bare = false}) {
    final String path = '${tmp.path}/$name';
    gitAt(tmp.path, <String>['init', '--quiet', if (bare) '--bare', path]);
    if (!bare) {
      identify(path);
    }
    return path;
  }

  String commit(String at, Map<String, String> files) {
    for (final MapEntry<String, String> e in files.entries) {
      File('$at/${e.key}')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(e.value);
    }
    gitAt(at, <String>['add', '.']);
    gitAt(at, <String>['commit', '--quiet', '-m', 'c']);
    return gitAt(at, <String>['rev-parse', 'HEAD']);
  }

  /// 有两个提交的源，和它的 blob:none 部分克隆（检出了第二个，第一个的 a.txt 缺）。
  ({String path, String first, String second, List<String> Function() asked})
  partial() {
    final String src = repo('src');
    gitAt(src, <String>['config', 'uploadpack.allowFilter', 'true']);
    gitAt(src, <String>['config', 'uploadpack.allowAnySHA1InWant', 'true']);
    final String first = commit(src, <String, String>{
      'd/a.txt': '一',
      'd/b.txt': '不变',
    });
    final String second = commit(src, <String, String>{'d/a.txt': '二'});
    final String path = '${tmp.path}/partial clone';
    final File log = File('${tmp.path}/asked');
    // clone -c 写进克隆自己的配置：以后每次向源要东西都留一行（--upload-pack 只管这一次）。
    gitAt(tmp.path, <String>[
      'clone',
      '--quiet',
      '--filter=blob:none',
      '-c',
      "remote.origin.uploadpack=echo asked >> '${log.path.replaceAll(r'\', '/')}'; "
          'git-upload-pack',
      Uri.directory(src).toString(),
      path,
    ]);
    identify(path);
    log.writeAsStringSync('');
    expect(
      gitAt(path, <String>[
        'rev-list',
        '--objects',
        '--missing=print',
        first,
      ]).split('\n').where((String l) => l.startsWith('?')),
      hasLength(1),
      reason: '没造出缺一个文件的部分克隆',
    );
    return (
      path: path,
      first: first,
      second: second,
      asked: () =>
          log.readAsLinesSync().where((String l) => l.isNotEmpty).toList(),
    );
  }

  test('留痕的 upload-pack 有效：按克隆自己的配置问一次就留下一行', () {
    final clone = partial();
    expect(
      Process.runSync(
        'git',
        <String>['cat-file', '-e', _nowhere],
        workingDirectory: clone.path,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).exitCode,
      isNot(0),
    );
    expect(clone.asked(), isNotEmpty);
  });

  test('gitAlternateObjectsEnvironment：对平台分隔符、反斜杠、引号、控制字符与中文做 C 引号转义', () {
    expect(
      gitQuoteAlternateObjectDir(r'C:\Users\中文\a b;c\box.git-bases/objects'),
      r'"C:\\Users\\中文\\a b;c\\box.git-bases/objects"',
    );
    expect(
      gitQuoteAlternateObjectDir('/tmp/a:b;c "d"\\中文/objects'),
      r'"/tmp/a:b;c \"d\"\\中文/objects"',
    );
    expect(gitQuoteAlternateObjectDir('a\tb\nc\rd\x01e'), r'"a\tb\nc\rd\001e"');

    // 哪个平台都跑这条：不按平台二选一（那会把整份文件钉在 Windows 上，
    // macOS 上的红就没人看见），Windows 存不了的名字在别处多跑一遍。
    final List<String> altNames = <String>['alt ;中文'];
    if (!Platform.isWindows) altNames.add('alt :;\\"中文');
    final String emptyBare = repo('empty-bare', bare: true);
    final File sample = File('${tmp.path}/sample.txt')..writeAsStringSync('一');
    for (final String altName in altNames) {
      final String altRepo = repo(altName, bare: true);
      final String blob = gitAt(altRepo, <String>[
        'hash-object',
        '-w',
        sample.path,
      ]);
      final String altObjects = '${Directory(altRepo).absolute.path}/objects';
      expect(
        gitAt(emptyBare, <String>[
          'cat-file',
          '-p',
          blob,
        ], env: gitAlternateObjectsEnvironment(altObjects)),
        '一',
        reason: altName,
      );
    }
  });

  test('commitsHere：缺的提交直接说没有，不问 promisor；worktree、alternates 都算', () {
    final clone = partial();
    expect(commitsHere(clone.path, <String>[]), isEmpty);
    expect(
      commitsHere(clone.path, <String>[clone.first, _nowhere, clone.second]),
      <String>{clone.first, clone.second},
    );
    expect(commitsHere(clone.path, <String>[_nowhere]), isEmpty);

    final String wt = '${tmp.path}/linked';
    gitAt(clone.path, <String>['worktree', 'add', '--quiet', '--detach', wt]);
    expect(commitsHere('$wt/d', <String>[clone.second, _nowhere]), <String>{
      clone.second,
    });

    final String shared = '${tmp.path}/shared';
    gitAt(tmp.path, <String>[
      'clone',
      '--quiet',
      '--shared',
      '--no-checkout',
      '${tmp.path}/src',
      shared,
    ]);
    expect(commitsHere(shared, <String>[clone.first]), <String>{clone.first});
    expect(clone.asked(), isEmpty);

    final String zhRepo = repo('中文仓库/sub');
    final String zhHead = commit(zhRepo, <String, String>{'中文.txt': '一'});
    expect(commitsHere(zhRepo, <String>[zhHead, _nowhere]), <String>{zhHead});

    expect(
      () => commitsHere(tmp.path, <String>[clone.first]),
      throwsA(isA<ProcessException>()),
      reason: '问不成不能当成「没有」',
    );
  });

  test('git_objects.py 与 Dart 这边同一个答案', () {
    final clone = partial();
    final ({String exe, List<String> lead})? python = _python();
    if (python == null) {
      markTestSkipped('没有 Python 3.8+');
      return;
    }
    final String blob = gitAt(clone.path, <String>[
      'rev-parse',
      '${clone.first}:d/a.txt',
    ]);
    final ProcessResult r = Process.runSync(
      python.exe,
      <String>[
        ...python.lead,
        '-c',
        'import sys\n'
            'sys.path.insert(0, sys.argv[1])\n'
            'from git_objects import missing_objects\n'
            'print(" ".join(sorted(missing_objects(sys.argv[2], sys.argv[3:]))))',
        Directory('../tool/git_hooks').absolute.path,
        clone.path,
        clone.first,
        blob,
        _nowhere,
      ],
      environment: <String, String>{'PYTHONDONTWRITEBYTECODE': '1'},
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(
      '${r.stdout}'.trim().split(' ')..sort(),
      <String>[blob, _nowhere]..sort(),
    );
    expect(clone.asked(), isEmpty);
  });

  test('工具里不再用 GIT_NO_LAZY_FETCH 问对象在不在：它只去掉下载，照样遍历', () {
    final List<String> bad = <String>[];
    for (final String dir in <String>['tool', '../tool', '../.claude']) {
      for (final File f in Directory(
        dir,
      ).listSync(recursive: true).whereType<File>()) {
        if (!RegExp(r'\.(dart|py|mjs|cjs|js|sh|ps1)$').hasMatch(f.path)) {
          continue;
        }
        final String text = utf8.decode(
          f.readAsBytesSync(),
          allowMalformed: true,
        );
        final String code = f.path.endsWith('.dart')
            ? maskComments(text)
            : f.path.endsWith('js')
            ? maskJsComments(text)
            : maskHashComments(text);
        for (final String line in const LineSplitter().convert(code)) {
          if (RegExp(
            r'''['"]?GIT_NO_LAZY_FETCH['"]?\s*[:=]''',
          ).hasMatch(line)) {
            bad.add('${f.path}: ${line.trim()}');
          }
        }
      }
    }
    expect(
      bad,
      isEmpty,
      reason: '改用 git_objects.dart / tool/git_hooks/git_objects.py',
    );
  });

  test('工具里设置 GIT_ALTERNATE_OBJECT_DIRECTORIES 必须经 git_objects.dart 转义', () {
    final List<String> bad = <String>[];
    for (final File f in Directory(
      'tool',
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final String norm = f.path.replaceAll(r'\', '/');
      if (norm.endsWith('tool/test_flow/git_objects.dart')) continue;
      final String code = maskComments(
        utf8.decode(f.readAsBytesSync(), allowMalformed: true),
      );
      for (final String line in const LineSplitter().convert(code)) {
        if (RegExp(
          r'''['"]GIT_ALTERNATE_OBJECT_DIRECTORIES['"]''',
        ).hasMatch(line)) {
          bad.add('$norm: ${line.trim()}');
        }
      }
    }
    expect(
      bad,
      isEmpty,
      reason: '改用 git_objects.dart 的 gitAlternateObjectsEnvironment（带 C 引号转义）',
    );
  });

  test(
    '工具里的 Process.run/runSync("git", ...) 必须显式指定 UTF-8 编码，不走 systemEncoding',
    () {
      // 校验扫描器本身：缺省或显式传 systemEncoding 都必须红；显式 utf8 / Utf8Codec / null 放行。
      expect(
        _gitProcessRunCallsMissingUtf8(
          "void _() { Process.runSync('git', <String>['show', 'HEAD:a.txt']); }",
        ),
        <String>['line 1: missing stdoutEncoding, missing stderrEncoding'],
      );
      expect(
        _gitProcessRunCallsMissingUtf8(
          "void _() { Process.run('git', <String>['status'], stdoutEncoding: utf8); }",
        ),
        <String>['line 1: missing stderrEncoding'],
      );
      expect(
        _gitProcessRunCallsMissingUtf8(
          "void _() { Process.runSync('git', <String>['status'], "
          'stdoutEncoding: systemEncoding, stderrEncoding: utf8); }',
        ),
        <String>['line 1: stdoutEncoding: systemEncoding'],
      );
      expect(
        _gitProcessRunCallsMissingUtf8(
          'void _() {\n'
          "// Process.runSync('git', <String>['status']);\n"
          "Process.runSync('git', <String>['archive', 'HEAD'], "
          'stdoutEncoding: null, stderrEncoding: utf8);\n'
          "Process.run('git', <String>['show', foo('a, b')], "
          'stdoutEncoding: utf8, stderrEncoding: utf8);\n'
          "Process.runSync('git', <String>['log'], "
          'stdoutEncoding: const Utf8Codec(allowMalformed: true), '
          'stderrEncoding: const Utf8Codec(allowMalformed: true));\n'
          '}',
        ),
        isEmpty,
      );

      final List<String> bad = <String>[];
      final List<File> files = <File>[
        for (final String dir in <String>['tool', '../tool'])
          for (final File f in Directory(
            dir,
          ).listSync(recursive: true).whereType<File>())
            if (f.path.endsWith('.dart')) f,
        File('test/tools/git_objects_test.dart'),
      ];
      for (final File f in files) {
        final String norm = f.path.replaceAll(r'\', '/');
        final String text = utf8.decode(
          f.readAsBytesSync(),
          allowMalformed: true,
        );
        for (final String hit in _gitProcessRunCallsMissingUtf8(text)) {
          bad.add('$norm: $hit');
        }
      }
      expect(
        bad,
        isEmpty,
        reason:
            'Windows 中文环境下 Process.run/runSync 默认按 CP936/GBK 解码 git 的 UTF-8 输出，'
            '会弄乱中文路径与内容；请显式传 stdoutEncoding: utf8（或 null）与 stderrEncoding: utf8',
      );
    },
  );

  group('推快照', () {
    late String mailbox;
    late CloudBox box;
    setUp(() {
      mailbox = repo('mailbox.git', bare: true);
      box = CloudBox(
        repo: '${tmp.path}/box.git',
        remote: mailbox,
        scratch: tmp,
      );
      addTearDown(box.close);
    });

    Future<List<String>> send(
      int machine,
      String at,
      String of, {
      List<String>? steps,
    }) async {
      final String branch = cloudBranch(machine, CloudLeg.code);
      await box.publishSnapshot(
        branch,
        gitAt(at, <String>['rev-parse', '$of^{tree}']),
        at: at,
        within: const Duration(minutes: 1),
        step: steps?.add,
        heard: () {},
      );
      return gitAt(mailbox, <String>['rev-list', branch]).split('\n');
    }

    /// 别的机器推的一份：它的提交这边没有。
    Future<void> elsewhere(int machine) async {
      final String other = repo('elsewhere-$machine');
      final String c = commit(other, <String, String>{'z': '$machine'});
      gitAt(other, <String>[
        'push',
        '--quiet',
        mailbox,
        '$c:refs/heads/${cloudBranch(machine, CloudLeg.code)}',
      ]);
    }

    test('分支上、别的分支上都是这边没有的提交：一次都不问 promisor', () async {
      final clone = partial();
      await elsewhere(1);
      await elsewhere(2);
      // 信箱这一端留着的引用，它的对象不在克隆里。
      await box.fetch(cloudBranch(2, CloudLeg.code));
      final List<String> steps = <String>[];
      expect(
        await send(1, clone.path, clone.second, steps: steps),
        hasLength(2),
        reason: '接在信箱里那份上面，它的目录向信箱要',
      );
      expect(clone.asked(), isEmpty);
      const List<String> looks = <String>[
        'asking the mailbox which snapshots it has',
        'looking whether the mailbox has it',
      ];
      expect(steps, <String>[
        'looking for its files',
        ...looks,
        // 轮到它时再看一次：等的时候别的可能已经送到。
        ...looks,
        'looking for one of them here',
        'asking the mailbox which files one of them has',
        'checking that every file to send is here',
        kCloudSending,
      ]);
      // 从链接工作区推，接在上一份上面。
      final String wt = '${tmp.path}/linked';
      gitAt(clone.path, <String>['worktree', 'add', '--quiet', '--detach', wt]);
      commit(wt, <String, String>{'d/c.txt': '新'});
      expect(await send(1, wt, 'HEAD'), hasLength(2));
      expect(clone.asked(), isEmpty);
      gitAt(mailbox, <String>['fsck', '--strict', '--no-dangling']);
    });

    test('基底仓路径带本平台分隔符与中文：GIT_ALTERNATE_OBJECT_DIRECTORIES 仍接得上基底', () async {
      final clone = partial();
      await elsewhere(1);
      final String separator = Platform.isWindows ? ';' : ':';
      final Directory sepDir = Directory('${tmp.path}/alt $separator中文')
        ..createSync();
      final CloudBox sepBox = CloudBox(
        repo: '${sepDir.path}/box.git',
        remote: mailbox,
        scratch: tmp,
      );
      addTearDown(sepBox.close);
      final String branch = cloudBranch(1, CloudLeg.code);
      await sepBox.publishSnapshot(
        branch,
        gitAt(clone.path, <String>['rev-parse', '${clone.second}^{tree}']),
        at: clone.path,
        within: const Duration(minutes: 1),
      );
      expect(
        gitAt(mailbox, <String>['rev-list', branch]).split('\n'),
        hasLength(2),
        reason: '路径含平台列表分隔符（Windows ";" / POSIX ":"）时也应能借用基底仓',
      );
      expect(clone.asked(), isEmpty);
      gitAt(mailbox, <String>['fsck', '--strict', '--no-dangling']);
    });

    test('几个调度器同时要基底的目录：谁都接得上，不整份重发（BUG-7016）', () async {
      final clone = partial();
      await elsewhere(9);
      final List<CloudBox> all = <CloudBox>[
        for (int i = 0; i < 4; i++)
          CloudBox(repo: '${tmp.path}/box.git', remote: mailbox, scratch: tmp),
      ];
      await Future.wait(<Future<void>>[
        for (final (int i, CloudBox b) in all.indexed)
          b.publishSnapshot(
            cloudBranch(i + 1, CloudLeg.code),
            gitAt(clone.path, <String>['rev-parse', '${clone.second}^{tree}']),
            at: clone.path,
            within: const Duration(minutes: 1),
            // 各是一个进程。
            uplink: CloudUplink(),
          ),
      ]);
      for (final (int i, CloudBox b) in all.indexed) {
        expect(
          gitAt(mailbox, <String>[
            'rev-list',
            '--count',
            cloudBranch(i + 1, CloudLeg.code),
          ]),
          '2',
        );
        await b.close();
      }
      expect(
        gitAt('${tmp.path}/box.git-bases', <String>[
          'for-each-ref',
          'refs/cloud-take',
        ]),
        isEmpty,
      );
    });

    test('当基底的那份缺文件不算缺树：照样当基底，也不为它下载', () async {
      final clone = partial();
      // 源头是完整的，由它推出第一份；它的提交再放进部分克隆，d/a.txt 的内容仍缺。
      final List<String> whole = await send(1, '${tmp.path}/src', clone.first);
      final ProcessResult raw = Process.runSync(
        'git',
        <String>['cat-file', 'commit', whole.single],
        workingDirectory: mailbox,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      final File body = File('${tmp.path}/body')
        ..writeAsStringSync('${raw.stdout}');
      expect(
        gitAt(clone.path, <String>[
          'hash-object',
          '-t',
          'commit',
          '-w',
          body.path,
        ]),
        whole.single,
      );
      expect((await send(1, clone.path, clone.second)).skip(1), whole);
      expect(clone.asked(), isEmpty);
      gitAt(mailbox, <String>['fsck', '--strict', '--no-dangling']);
    });

    test('要推的文件本身缺：单独一步一次下全，再推', () async {
      final clone = partial();
      final List<String> steps = <String>[];
      await send(1, clone.path, clone.first, steps: steps);
      expect(clone.asked(), hasLength(1));
      expect(steps, contains('downloading 1 file(s) this clone lacks'));
      expect(steps.last, kCloudSending);
      expect(
        gitAt(mailbox, <String>[
          'show',
          '${cloudBranch(1, CloudLeg.code)}:d/a.txt',
        ]),
        '一',
      );
    });

    test('只推一份（会话的作业）：缺的照样先下全，不看信箱有什么、不接在谁上面，分支在就不推', () async {
      final clone = partial();
      await send(1, clone.path, clone.second);
      final List<String> steps = <String>[];
      const String branch = 'claude/cloud-job-1';
      Future<void> once() => box.publishSnapshot(
        branch,
        gitAt(clone.path, <String>['rev-parse', '${clone.first}^{tree}']),
        at: clone.path,
        whole: true,
        expect: '',
        within: const Duration(minutes: 1),
        step: steps.add,
      );
      await once();
      expect(steps, <String>[
        'looking for its files',
        'checking that every file to send is here',
        'downloading 1 file(s) this clone lacks',
        'checking that every file to send is here',
        kCloudSending,
      ]);
      expect(gitAt(mailbox, <String>['rev-list', '--count', branch]), '1');
      expect(gitAt(mailbox, <String>['show', '$branch:d/a.txt']), '一');
      gitAt(mailbox, <String>[
        'update-ref',
        'refs/heads/$branch',
        gitAt(mailbox, <String>['rev-parse', cloudBranch(1, CloudLeg.code)]),
      ]);
      await expectLater(once(), throwsA(isA<CloudBoxError>()));
    });

    test('下载也没有：说清是哪一步，不去推', () async {
      final clone = partial();
      gitAt(clone.path, <String>[
        'config',
        'remote.origin.url',
        '${tmp.path}/gone',
      ]);
      final List<String> steps = <String>[];
      await expectLater(
        send(1, clone.path, clone.first, steps: steps),
        throwsA(
          isA<CloudBoxError>().having(
            (CloudBoxError e) => e.message,
            'message',
            startsWith('downloading 1 file(s) this clone lacks: '),
          ),
        ),
      );
      expect(steps, isNot(contains(kCloudSending)));
    });

    test('准备的一步超时：报那一步，不当成「没有」，也不去推', () async {
      final clone = partial();
      await elsewhere(1);
      final _Hung hung = _Hung(
        repo: '${tmp.path}/box.git',
        remote: mailbox,
        scratch: tmp,
      );
      addTearDown(hung.close);
      final List<String> steps = <String>[];
      await expectLater(
        hung.publishSnapshot(
          cloudBranch(1, CloudLeg.code),
          gitAt(clone.path, <String>['rev-parse', 'HEAD^{tree}']),
          at: clone.path,
          within: const Duration(minutes: 1),
          step: steps.add,
        ),
        throwsA(
          isA<CloudBoxGaveUp>().having(
            (CloudBoxGaveUp e) => e.message,
            'message',
            allOf(
              startsWith('looking for one of them here: not done after '),
              contains('git hang took more than'),
            ),
          ),
        ),
      );
      expect(steps.last, 'looking for one of them here');
    });

    test('准备的每一步都比「推送没动静」的时限短', () {
      for (final Duration d in <Duration>[
        kCloudAskLimit,
        kCloudBaseLimit,
        kCloudCheckLimit,
        kCloudFillSilence,
      ]) {
        // 结束进程、收输出最多再要 15 秒。
        expect(d + const Duration(seconds: 15), lessThan(kDistPushStall));
      }
    });

    test('调度器那边听得到每一步的名字', () async {
      final clone = partial();
      await box.publish(cloudBranch(1, CloudLeg.outbox), <String, String>{
        kCloudStateFile: await box.store(
          CloudOut(
            boot: '0123456789abcdef',
            beat: 1,
            atMs: DateTime.now().millisecondsSinceEpoch,
            hello: const <String, String>{},
            exits: const <String, int?>{},
          ).encode(),
        ),
      });
      final CloudLink link = CloudLink(machine: 1, box: box);
      addTearDown(link.close);
      await link.look();
      expect(link.up, isNotNull);
      final Process p = await link.start('git', <String>[
        'push',
        '--progress',
        'cloud@cloud-1:checkout',
        '+${clone.second}:refs/dist/x',
      ], workingDirectory: clone.path);
      final Completer<void> sending = Completer<void>();
      final StringBuffer err = StringBuffer();
      final Future<void> heard = p.stderr.transform(utf8.decoder).forEach((
        String s,
      ) {
        err.write(s);
        if (!sending.isCompleted && '$err'.contains(kCloudSending)) {
          sending.complete();
        }
      });
      await p.stdin.close();
      await sending.future;
      await link.end(p);
      await heard;
      expect('$err'.trim().split('\n').toSet().toList(), <String>[
        'fushi-cloud: reading the snapshot',
        'fushi-cloud: looking for its files',
        'fushi-cloud: asking the mailbox which snapshots it has',
        'fushi-cloud: looking whether the mailbox has it',
        'fushi-cloud: looking for one of them here',
        'fushi-cloud: asking the mailbox which files one of them has',
        'fushi-cloud: checking that every file to send is here',
        'fushi-cloud: $kCloudSending',
      ]);
    });
  });
}

/// 查对象的那一步到时限还没答：换成一条自己不会结束的命令。时限给 0、仍跑真的 rev-list，
/// 机器忙时它会先于定时器结束，就成了一次正常的回答。
class _Hung extends CloudBox {
  _Hung({required super.repo, required super.remote, required super.scratch});

  @override
  Future<String> git(
    List<String> args, {
    String? input,
    String? index,
    String? at,
    String? objects,
    String? lent,
    Duration? within,
    Future<void>? stop,
    void Function()? heard,
  }) async {
    final bool hangs = args.first == 'rev-list';
    if (hangs) {
      await super.git(<String>['config', 'alias.hang', '!sleep 600'], at: at);
    }
    return super.git(
      hangs ? <String>['hang'] : args,
      input: input,
      index: index,
      at: at,
      objects: objects,
      lent: lent,
      within: hangs ? Duration.zero : within,
      stop: stop,
      heard: heard,
    );
  }
}

({String exe, List<String> lead})? _python() {
  for (final ({String exe, List<String> lead}) c
      in <({String exe, List<String> lead})>[
        (exe: 'python3', lead: const <String>[]),
        (exe: 'python', lead: const <String>[]),
        (exe: 'py', lead: const <String>['-3']),
      ]) {
    try {
      final ProcessResult r = Process.runSync(c.exe, <String>[
        ...c.lead,
        '-c',
        'import sys; sys.exit(sys.version_info < (3, 8))',
      ]);
      if (r.exitCode == 0) return c;
    } on ProcessException {
      continue;
    }
  }
  return null;
}

/// 找出 [source] 中调用 `Process.run('git', ...)` / `Process.runSync('git', ...)`
/// 却漏传 `stdoutEncoding` / `stderrEncoding` 或传了 `systemEncoding` 的位置（走语法树，不用正则）。
List<String> _gitProcessRunCallsMissingUtf8(String source) {
  final ParseStringResult parsed = parseString(
    content: source,
    throwIfDiagnostics: false,
  );
  final List<String> bad = <String>[];
  parsed.unit.visitChildren(_GitProcessRunUtf8Visitor(parsed.lineInfo, bad));
  return bad;
}

class _GitProcessRunUtf8Visitor extends RecursiveAstVisitor<void> {
  _GitProcessRunUtf8Visitor(this._lineInfo, this._bad);

  final LineInfo _lineInfo;
  final List<String> _bad;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    final String methodName = node.methodName.name;
    if (methodName != 'run' && methodName != 'runSync') return;
    final Expression? target = receiverOf(node);
    final bool isProcessTarget =
        (target is SimpleIdentifier && target.name == 'Process') ||
        (target is PrefixedIdentifier && target.identifier.name == 'Process');
    if (!isProcessTarget) return;

    final NodeList<Argument> args = node.argumentList.arguments;
    if (args.isEmpty) return;
    final Argument first = args.first;
    if (first is! SimpleStringLiteral || first.value != 'git') return;

    Expression? namedValue(String key) {
      for (final Argument a in args.skip(1)) {
        if (a is NamedArgument && a.name.lexeme == key) {
          return a.argumentExpression;
        }
      }
      return null;
    }

    bool isSystemEncoding(Expression expr) =>
        (expr is SimpleIdentifier && expr.name == 'systemEncoding') ||
        (expr is PrefixedIdentifier &&
            expr.identifier.name == 'systemEncoding');

    final Expression? outEnc = namedValue('stdoutEncoding');
    final Expression? errEnc = namedValue('stderrEncoding');
    final List<String> issues = <String>[
      if (outEnc == null)
        'missing stdoutEncoding'
      else if (isSystemEncoding(outEnc))
        'stdoutEncoding: systemEncoding',
      if (errEnc == null)
        'missing stderrEncoding'
      else if (isSystemEncoding(errEnc))
        'stderrEncoding: systemEncoding',
    ];
    if (issues.isNotEmpty) {
      final int line = _lineInfo.getLocation(node.offset).lineNumber;
      _bad.add('line $line: ${issues.join(', ')}');
    }
  }
}

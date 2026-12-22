import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:test/test.dart';

import '../../tool/patched_pub.dart';
import '../../tool/test_flow/sha256_hex.dart';
import '../helpers/real_until.dart';
import '../helpers/redirection_guard.dart';

/// fushi/tool/patched_pub.dart：打过补丁的第三方包按内容寻址放在 pub cache 之外，
/// 每个 checkout 用自己的链接指过去；全局 pub cache 永远不被补丁改写。
///
/// 起因：旧 ci/apply-patches.sh 把 ci/patches 直接 cp 进全机共用的 pub cache 且不还原，
/// 一个分支 bootstrap / dist prepare 一次，同机所有 checkout 都编进它的补丁（实测
/// arch/playback-kernels 的 media_kit 补丁让别的分支报 seekEvents / tagNextSeek 未定义），
/// dist 的两个 slot 互相覆盖。这里用一个本地 hosted 服务器、临时 pub cache 与临时 store
/// 回放「A 分支带补丁、B 分支不带、交替 bootstrap」与「旧分支污染过的缓存被恢复」。
void main() {
  late Directory tmp;
  late HttpServer server;
  late String hosted;
  late String hostDir;
  int archiveRequests = 0;
  // true: the archive download sends a few bytes, then nothing (a hung transfer).
  bool stallArchive = false;
  final Map<String, Uint8List> archives = <String, Uint8List>{};

  // 上游 foo 1.0.0。
  final Map<String, List<int>> upstream = <String, List<int>>{
    'pubspec.yaml': utf8.encode('name: foo\nversion: 1.0.0\n'),
    'lib/foo.dart': utf8.encode('int answer() => 1;\n'),
    'lib/src/util.dart': utf8.encode('int util() => 2;\n'),
    'tool/run.sh': utf8.encode('#!/bin/sh\necho hi\n'),
  };

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('patched_pub_test_');
    archiveRequests = 0;
    stallArchive = false;
    archives
      ..clear()
      ..['foo-1.0.0'] = Uint8List.fromList(
        gzip.encode(_tar(upstream, executables: <String>{'tool/run.sh'})),
      );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    hosted = 'http://127.0.0.1:${server.port}';
    hostDir = '127.0.0.1%58${server.port}';
    server.listen((HttpRequest req) async {
      final String p = req.uri.path;
      final RegExpMatch? api = RegExp(
        r'^/api/packages/(\w+)/versions/(.+)$',
      ).firstMatch(p);
      final RegExpMatch? arc = RegExp(
        r'^/archives/(.+)\.tar\.gz$',
      ).firstMatch(p);
      if (api != null) {
        final String id = '${api[1]}-${Uri.decodeComponent(api[2]!)}';
        final Uint8List? a = archives[id];
        if (a == null) {
          req.response.statusCode = 404;
        } else {
          req.response.write(
            jsonEncode(<String, String>{
              'archive_url': '$hosted/archives/$id.tar.gz',
              'archive_sha256': crypto.sha256.convert(a).toString(),
            }),
          );
        }
      } else if (arc != null && archives.containsKey(arc[1])) {
        archiveRequests++;
        if (stallArchive) {
          req.response.add(archives[arc[1]]!.sublist(0, 10));
          await req.response.flush();
          // Hang until the client gives up (or tearDown closes the server).
          await Future<void>.delayed(const Duration(seconds: 30));
          return;
        }
        req.response.add(archives[arc[1]]!);
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    // A just-written store/used marker can still be busy on Windows.
    // Keep this standalone Dart suite independent of Flutter's backup service.
    for (int attempt = 0; ; attempt++) {
      try {
        await tmp.delete(recursive: true);
        break;
      } on FileSystemException catch (e) {
        if (!Platform.isWindows ||
            attempt >= 4 ||
            !const <int>{5, 32, 145}.contains(e.osError?.errorCode)) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 25 << attempt));
      }
    }
  });

  String sha(List<int> b) => crypto.sha256.convert(b).toString();

  /// 一个 checkout：[patch] 为 null 表示这个分支不打 foo 的补丁。
  String checkout(String name, {Map<String, String>? patch}) {
    final String root = '${tmp.path}/$name';
    Directory(root).createSync(recursive: true);
    final StringBuffer pubspec = StringBuffer('name: ws\n');
    final StringBuffer lock = StringBuffer('packages:\n');
    if (patch != null) {
      pubspec.write(
        'dependency_overrides:\n  foo:\n    path: .dart_tool/fushi_patched/foo\n',
      );
      patch.forEach((String rel, String content) {
        File('$root/ci/patches/hosted/foo-1.0.0/$rel')
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
      });
      File('$root/ci/patches/hosted.sha256')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '# pins\n${sha(archives['foo-1.0.0']!)}  foo-1.0.0\n',
        );
      lock.write(
        '  foo:\n    dependency: "direct overridden"\n    description:\n'
        '      path: ".dart_tool/fushi_patched/foo"\n      relative: true\n'
        '    source: path\n    version: "1.0.0"\n',
      );
    } else {
      lock.write(
        '  foo:\n    dependency: transitive\n    description:\n'
        '      name: foo\n      sha256: ${sha(archives['foo-1.0.0']!)}\n'
        '      url: "$hosted"\n    source: hosted\n    version: "1.0.0"\n',
      );
    }
    File('$root/pubspec.yaml').writeAsStringSync(pubspec.toString());
    File('$root/pubspec.lock').writeAsStringSync(lock.toString());
    return root;
  }

  String cacheDir() => '${tmp.path}/pub-cache';
  String fooInCache() => '${cacheDir()}/hosted/$hostDir/foo-1.0.0';

  /// pub 一次解压出来的 foo（所有文件同一时刻）。
  void seedPristineCache({DateTime? at}) {
    final DateTime t = at ?? DateTime(2026, 10, 8, 2, 3);
    upstream.forEach((String rel, List<int> bytes) {
      File('${fooInCache()}/$rel')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes)
        ..setLastModifiedSync(t);
    });
  }

  Map<String, String> digest(String dir) => <String, String>{
    for (final FileSystemEntity e in Directory(dir).listSync(recursive: true))
      if (e is File)
        e.path.substring(dir.length).replaceAll(r'\', '/'): sha(
          e.readAsBytesSync(),
        ),
  };

  // Match the CLI unless the contract being exercised is specifically
  // about copies or links. Windows consumers cannot rely on junctions.
  PatchedPubEnv env(
    String repo,
    List<String> log, {
    Duration stall = const Duration(seconds: 60),
    bool? copy,
  }) => PatchedPubEnv(
    repoRoot: repo,
    pubCache: cacheDir(),
    store: '${tmp.path}/store',
    hostedUrl: hosted,
    log: log.add,
    httpStall: stall,
    copyEntries: copy,
  );

  group('pub.dev archive lookup', () {
    const direct = 'https://pub.dev/api/archives/foo-1.0.0%2B4.tar.gz';
    const metadata = 'https://pub.dev/api/packages/foo/versions/1.0.0%2B4';
    const moved = 'https://cdn.example.org/foo.tar.gz';
    final data = Uint8List.fromList([1, 2, 3]);
    final pin = sha256Hex(data);
    late PatchedPubEnv host;
    late List<String> requests;
    setUp(() {
      requests = [];
      host = PatchedPubEnv(
        repoRoot: tmp.path,
        pubCache: '${tmp.path}/cache',
        store: '${tmp.path}/store',
        hostedUrl: 'https://pub.dev',
      );
    });
    Future<Uint8List> download({
      String? digest,
      int? status,
      String url = moved,
    }) => hostedArchive(
      host,
      'foo',
      '1.0.0+4',
      expectSha256: digest,
      getBytes:
          (path, {required stall, headers = const <String, String>{}}) async {
            requests.add(path);
            if (path == metadata) {
              expect(headers['accept'], 'application/vnd.pub.v2+json');
              return utf8.encode(
                jsonEncode({'archive_url': url, 'archive_sha256': pin}),
              );
            }
            if (path == direct && status != null) {
              throw ArchiveHttpException(path, status);
            }
            return data;
          },
    );
    test('pin downloads once, rechecks cache and repairs corruption', () async {
      expect(await download(digest: pin), data);
      expect(await download(digest: pin), data);
      expect(requests, [direct]);
      File('${host.store}/archives/foo-1.0.0+4.tar.gz').writeAsBytesSync([0]);
      expect(await download(digest: pin), data);
      expect(requests, [direct, direct]);
    });
    test('unlocked archive needs registry URL and digest', () async {
      expect(await download(), data);
      expect(requests, [metadata, moved]);
    });
    test('re-discover a moved archive on 404', () async {
      expect(await download(digest: pin, status: 404), data);
      expect(requests, [direct, metadata, moved]);
    });
    test('avoid repeating a gone URL', () async {
      await expectLater(
        download(digest: pin, status: 410, url: direct),
        throwsA(isA<ArchiveHttpException>()),
      );
      expect(requests, [direct, metadata]);
    });
    test('no retry on server error', () async {
      await expectLater(
        download(digest: pin, status: 500),
        throwsA(isA<ArchiveHttpException>()),
      );
      expect(requests, [direct]);
    });
    test('never accept a different digest even after discovery', () async {
      for (final status in <int?>[null, 404]) {
        await expectLater(
          download(digest: sha256Hex(Uint8List(0)), status: status),
          throwsA(isA<PatchedPubException>()),
        );
        expect(
          File('${host.store}/archives/foo-1.0.0+4.tar.gz').existsSync(),
          isFalse,
        );
      }
      expect(requests, [direct, direct, metadata, moved]);
    });
  });

  String linkTarget(String repo) =>
      Link('$repo/$kLinkDir/foo').targetSync().replaceAll(r'\', '/');

  // Verify the actual checkout view before comparing immutable store keys.
  String checkoutEntry(String repo) {
    final PatchedPubEnv host = env(repo, <String>[]);
    final String view = '$repo/$kLinkDir/foo';
    expect(FileSystemEntity.isLinkSync(view), !Platform.isWindows);
    expect(checkLinks(host), isEmpty);
    if (!host.copyEntries) return linkTarget(repo);
    final String key = storeKey(readTargets(repo).single);
    expect(entryComplete(Directory(view), key), isTrue);
    final String entry = '${host.store}/$key'.replaceAll(r'\', '/');
    expect(entryComplete(Directory(entry), key), isTrue);
    return entry;
  }

  String dartExe() {
    final String? sdk = Platform.environment['FLUTTER_ROOT'];
    expect(sdk, isNotNull, reason: 'flutter test 会把 FLUTTER_ROOT 传给测试进程');
    return '$sdk/bin/cache/dart-sdk/bin/dart${Platform.isWindows ? '.exe' : ''}';
  }

  test('sha256 与 package:crypto 逐位一致（含 55/56/64 字节边界）', () {
    final Random r = Random(7);
    for (final int n in <int>[0, 1, 55, 56, 63, 64, 65, 1000, 70000]) {
      final List<int> data = List<int>.generate(n, (_) => r.nextInt(256));
      expect(sha256Hex(data), sha(data), reason: 'length $n');
    }
  });

  test('tar：ustar prefix 长路径、pax path、可执行位都读得出', () {
    final String longDir = List<String>.filled(12, 'segment').join('/');
    final Uint8List bytes = _tar(
      <String, List<int>>{
        '$longDir/a.dart': utf8.encode('a'),
        '$longDir/b.dart': utf8.encode('b'),
        'bin/x.sh': utf8.encode('x'),
      },
      executables: <String>{'bin/x.sh'},
      paxPaths: <String>{'$longDir/a.dart'},
    );
    final TarTree t = readTar(bytes);
    expect(t.files.keys.toSet(), <String>{
      '$longDir/a.dart',
      '$longDir/b.dart',
      'bin/x.sh',
    });
    expect(utf8.decode(t.files['$longDir/a.dart']!), 'a');
    expect(utf8.decode(t.files['$longDir/b.dart']!), 'b');
    expect(t.executables, <String>{'bin/x.sh'});
  });

  test('A 分支带补丁、B 分支不带，交替跑：各拿各的，全局 pub cache 一个字节都不变', () async {
    seedPristineCache();
    final Map<String, String> before = digest(cacheDir());
    final String a = checkout(
      'a',
      patch: <String, String>{
        'lib/foo.dart': 'int answer() => 42;\n',
        'lib/src/native_seek.dart': 'int seek() => 3;\n',
      },
    );
    final String b = checkout('b');
    final List<String> logA = <String>[];
    final List<String> logB = <String>[];

    expect(checkLinks(env(a, logA)), isNotEmpty, reason: '还没链接时 check 必须报缺');
    await healPubCache(env(a, logA));
    await linkAll(env(a, logA));
    await healPubCache(env(b, logB));
    await linkAll(env(b, logB));
    await healPubCache(env(a, logA));
    await linkAll(env(a, logA));

    // A 看到的 foo = 上游 + 覆盖。
    final String fooA = '$a/$kLinkDir/foo';
    expect(
      File('$fooA/lib/foo.dart').readAsStringSync(),
      'int answer() => 42;\n',
    );
    expect(File('$fooA/lib/src/native_seek.dart').existsSync(), isTrue);
    expect(
      File('$fooA/lib/src/util.dart').readAsStringSync(),
      'int util() => 2;\n',
    );
    expect(checkLinks(env(a, logA)), isEmpty);
    // checkout 对应的 store 条目在 pub cache 之外，键含包、版本和补丁哈希。
    expect(
      checkoutEntry(a),
      startsWith('${tmp.path}/store/'.replaceAll(r'\', '/')),
    );
    expect(checkoutEntry(a), matches(RegExp(r'/foo-1\.0\.0-[0-9a-f]{16}$')));
    if (!Platform.isWindows) {
      expect(
        File('$fooA/tool/run.sh').statSync().mode & 0x49,
        isNot(0),
        reason: '上游的可执行位要保留（pub 解压时也保留）',
      );
    }
    // B 不打 foo 的补丁：什么都不链（只有说明文件）。
    expect(
      Directory('$b/$kLinkDir').listSync(followLinks: false).whereType<Link>(),
      isEmpty,
    );
    // 同一份补丁只建一次，后来者复用。
    expect(logA.where((String l) => l.contains('built ')).length, 1);
    // 全局 pub cache 原封不动（B 编到的就是 pub.dev 原包）。
    expect(digest(cacheDir()), before);
    expect(
      File('${fooInCache()}/lib/src/native_seek.dart').existsSync(),
      isFalse,
    );
  });

  test('副本布局（Windows 一律如此，BUG-5805）：完整副本、check 认它；键不变就复用，'
      '补丁一变换成新条目的副本；旧版本留下的链接 / junction 换成副本', () async {
    seedPristineCache();
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final List<String> log = <String>[];
    PatchedPubEnv copying() => env(a, log, copy: true);
    // 旧版本（链接布局）留下的：指向条目的链接（Windows 上是 junction）。
    await linkAll(env(a, log, copy: false));
    final String foo = '$a/$kLinkDir/foo';
    expect(FileSystemEntity.isLinkSync(foo), isTrue);
    expect(
      checkLinks(copying()),
      contains(contains('is a link')),
      reason: '副本布局下链接本身就是问题',
    );

    await linkAll(copying());
    expect(FileSystemEntity.isLinkSync(foo), isFalse, reason: '不留链接');
    expect(
      File('$foo/lib/foo.dart').readAsStringSync(),
      'int answer() => 42;\n',
    );
    expect(
      File('$foo/lib/src/util.dart').readAsStringSync(),
      'int util() => 2;\n',
    );
    expect(File('$foo/$kEntryManifest').existsSync(), isTrue);
    expect(checkLinks(copying()), isEmpty);
    expect(log.where((String l) => l.contains('a copy of')), hasLength(1));
    // 同一个键：原样复用，不再复制，也不留临时目录。
    await linkAll(copying());
    expect(log.where((String l) => l.contains('a copy of')), hasLength(1));
    expect(
      Directory('$a/$kLinkDir').listSync().map(
        (FileSystemEntity e) => e.path.replaceAll(r'\', '/').split('/').last,
      ),
      isNot(contains(startsWith('foo.copy-'))),
    );
    // 补丁变了：副本换成新条目的。
    File(
      '$a/ci/patches/hosted/foo-1.0.0/lib/foo.dart',
    ).writeAsStringSync('int answer() => 43;\n');
    expect(
      checkLinks(copying()),
      contains(contains('not a complete copy')),
      reason: '旧副本的键已过期',
    );
    await linkAll(copying());
    expect(
      File('$foo/lib/foo.dart').readAsStringSync(),
      'int answer() => 43;\n',
    );
    expect(checkLinks(copying()), isEmpty);
    // 本机默认布局就是 CLI 的布局：Windows 副本、其余链接。
    expect(env(a, log).copyEntries, Platform.isWindows);
  });

  test('副本布局：副本完好时 store 里的条目被 gc 掉、又断网，link 照样成功（副本就是条目）', () async {
    seedPristineCache();
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final List<String> log = <String>[];
    await linkAll(env(a, log, copy: true));
    final String store = '${tmp.path}/store';
    final List<Directory> entries = Directory(store)
        .listSync()
        .whereType<Directory>()
        .where((Directory d) => d.path.contains('foo-1.0.0-'))
        .toList();
    expect(entries, hasLength(1));
    // 闲置过 14 天：副本不算「链着」，条目与归档都被回收。
    gcStore(
      env(a, log, copy: true),
      now: DateTime.now().add(const Duration(days: 15)),
    );
    expect(entries.single.existsSync(), isFalse, reason: 'gc 回收了条目');
    expect(File('$store/archives/foo-1.0.0.tar.gz').existsSync(), isFalse);
    // 断网（hosted 指向没人听的端口）：仍不需要 store。
    final PatchedPubEnv offline = PatchedPubEnv(
      repoRoot: a,
      pubCache: cacheDir(),
      store: store,
      hostedUrl: 'http://127.0.0.1:9',
      log: log.add,
      httpStall: const Duration(seconds: 2),
      copyEntries: true,
    );
    await linkAll(offline);
    expect(
      File('$a/$kLinkDir/foo/lib/foo.dart').readAsStringSync(),
      'int answer() => 42;\n',
    );
    expect(checkLinks(offline), isEmpty);
    expect(log.where((String l) => l.contains('a copy of')), hasLength(1));
  });

  test('RedirectionGuard 强制拒走非管理员建的 junction（errno 448，BUG-5805）：'
      '这样的进程里跑 link，再由同样的进程读补丁包，照样读得到', () async {
    seedPristineCache();
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final Map<String, String> pubEnv = <String, String>{
      'PUB_CACHE': cacheDir(),
      'FUSHI_PATCHED_PUB_STORE': '${tmp.path}/store',
      'PUB_HOSTED_URL': hosted,
    };
    // 对照：先证明这台机器上这条缓解真的生效——同样的进程走不通一个
    // junction（否则下面的「读得到」什么也证明不了）。
    final Directory target = Directory('${tmp.path}/junction-target')
      ..createSync();
    File('${target.path}/ok').writeAsStringSync('ok');
    // A junction explicitly (Link.create makes a symlink under Developer
    // Mode, which RedirectionGuard does not cover), as this account.
    final String junction = '${tmp.path}/junction';
    final ProcessResult made = Process.runSync('cmd', <String>[
      '/c',
      'mklink',
      '/J',
      junction.replaceAll('/', r'\'),
      target.path.replaceAll('/', r'\'),
    ]);
    expect(made.exitCode, 0, reason: '${made.stdout}${made.stderr}');
    final ProcessResult control = await redirectionGuarded(dartExe(), <String>[
      'read',
      '$junction/ok',
    ]);
    if (control.exitCode == kRedirectionGuardUnavailable) {
      markTestSkipped('this Windows has no RedirectionGuard');
      return;
    }
    if (control.exitCode == 0) {
      // An elevated token makes trusted junctions: nothing to refuse.
      markTestSkipped('junctions made by this (admin) token are trusted');
      return;
    }
    expect(
      control.exitCode,
      kRedirectionGuardRefused,
      reason: '强制的进程必须拒走 junction：${control.stdout}${control.stderr}',
    );
    expect('${control.stdout}', contains('errno 448'));

    final ProcessResult link = await redirectionGuarded(dartExe(), <String>[
      'run',
      dartExe(),
      'tool/patched_pub.dart',
      'link',
      '--repo=$a',
    ], environment: pubEnv);
    expect(link.exitCode, 0, reason: '${link.stdout}${link.stderr}');
    final ProcessResult read = await redirectionGuarded(dartExe(), <String>[
      'read',
      '$a/$kLinkDir/foo/lib/foo.dart',
    ]);
    expect(read.exitCode, 0, reason: '${read.stdout}${read.stderr}');
    expect('${read.stdout}', contains('int answer() => 42;'));
    expect(checkLinks(env(a, <String>[], copy: true)), isEmpty);
  }, skip: Platform.isWindows ? false : 'RedirectionGuard is Windows only');

  test('补丁内容一变就是新条目：旧条目不被改写（别的 checkout 还在用）', () async {
    seedPristineCache();
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final String a2 = checkout(
      'a2',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    await linkAll(env(a, <String>[]));
    await linkAll(env(a2, <String>[]));
    final String first = checkoutEntry(a);
    expect(checkoutEntry(a2), first, reason: '同一份补丁在两个 checkout 里是同一个条目');

    File(
      '$a/ci/patches/hosted/foo-1.0.0/lib/foo.dart',
    ).writeAsStringSync('int answer() => 43;\n');
    expect(checkLinks(env(a, <String>[])), isNotEmpty, reason: '补丁变了，链接就过期');
    await linkAll(env(a, <String>[]));
    expect(checkoutEntry(a), isNot(first));
    expect(
      File('$a/$kLinkDir/foo/lib/foo.dart').readAsStringSync(),
      'int answer() => 43;\n',
    );
    expect(
      File('$first/lib/foo.dart').readAsStringSync(),
      'int answer() => 42;\n',
    );
    expect(
      File('$a2/$kLinkDir/foo/lib/foo.dart').readAsStringSync(),
      'int answer() => 42;\n',
    );
  });

  test('旧分支污染过的 pub cache：按原包恢复，构建产物目录不动，干净的包不下载', () async {
    final DateTime extracted = DateTime(2026, 10, 8, 2, 3);
    seedPristineCache(at: extracted);
    final String b = checkout('b');
    // 旧 apply-patches.sh 一分钟后 cp 进来的：改一个上游文件、加一个上游目录里的新文件。
    final DateTime patched = extracted.add(const Duration(minutes: 1));
    File('${fooInCache()}/lib/foo.dart')
      ..writeAsStringSync('int answer() => 42;\n')
      ..setLastModifiedSync(patched);
    File('${fooInCache()}/lib/src/native_seek.dart')
      ..writeAsStringSync('int seek() => 3;\n')
      ..setLastModifiedSync(patched);
    // 构建往包里下载的东西（上游没有这个目录），恢复时要留着。
    File('${fooInCache()}/third_party/libwebrtc/lib.bin')
      ..createSync(recursive: true)
      ..writeAsStringSync('downloaded')
      ..setLastModifiedSync(patched);

    final List<String> log = <String>[];
    await healPubCache(env(b, log));
    expect(
      File('${fooInCache()}/lib/foo.dart').readAsStringSync(),
      'int answer() => 1;\n',
    );
    expect(
      File('${fooInCache()}/lib/src/native_seek.dart').existsSync(),
      isFalse,
    );
    expect(
      File('${fooInCache()}/third_party/libwebrtc/lib.bin').existsSync(),
      isTrue,
    );
    expect(log.join('\n'), contains('restored pub cache foo-1.0.0'));
    expect(archiveRequests, 1);

    // 再跑一次：已核对过、没变，不再比、不再下载。
    final List<String> again = <String>[];
    await healPubCache(env(b, again));
    expect(again.join('\n'), contains('0 compared'));
    expect(archiveRequests, 1);
  });

  test('pub 一次解压出来的干净包：不比对、不下载', () async {
    seedPristineCache();
    final String b = checkout('b');
    final List<String> log = <String>[];
    await healPubCache(env(b, log));
    expect(log.join('\n'), contains('0 compared'));
    expect(archiveRequests, 0);
  });

  test('归档与钉住的 sha256 不符：拒绝建条目', () async {
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    File(
      '$a/ci/patches/hosted.sha256',
    ).writeAsStringSync('${'0' * 64}  foo-1.0.0\n');
    await expectLater(
      linkAll(env(a, <String>[])),
      throwsA(isA<PatchedPubException>()),
    );
    expect(Directory('$a/$kLinkDir/foo').existsSync(), isFalse);
  });

  test('补丁目录没有钉 sha256 / override 找不到补丁目录：直接报错，不静默跳过', () {
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'x'},
    );
    File('$a/ci/patches/hosted.sha256').writeAsStringSync('# none\n');
    expect(() => readTargets(a), throwsA(isA<PatchedPubException>()));
    final String c = checkout('c');
    File('$c/pubspec.yaml').writeAsStringSync(
      'name: ws\ndependency_overrides:\n  bar:\n    path: .dart_tool/fushi_patched/bar\n',
    );
    expect(() => readTargets(c), throwsA(isA<PatchedPubException>()));
  });

  test('同一 checkout 两个 link 同时跑：按 checkout 串行，后来者等前一个换完链接', () async {
    // 删链接 + 建链接不是一步（junction 不能 rename 盖过另一个），两个进程交错时
    // 会撞上对方删到一半 / 建到一半的链接（实测 6 路并发 240 次里 199 次报错）。
    // 这里用别的进程持锁，确认 link 在锁放开之前什么都不碰、放开之后正常完成。
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final String? sdk = Platform.environment['FLUTTER_ROOT'];
    expect(sdk, isNotNull, reason: 'flutter test 会把 FLUTTER_ROOT 传给测试进程');
    final String dart =
        '$sdk/bin/cache/dart-sdk/bin/dart${Platform.isWindows ? '.exe' : ''}';
    Directory('$a/$kLinkDir').createSync(recursive: true);
    final RandomAccessFile held = File(
      '$a/$kLinkDir.lock',
    ).openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
    final Process p = await Process.start(
      dart,
      <String>['tool/patched_pub.dart', 'link', '--repo=$a'],
      environment: <String, String>{
        'PUB_CACHE': cacheDir(),
        'FUSHI_PATCHED_PUB_STORE': '${tmp.path}/store',
        'PUB_HOSTED_URL': hosted,
      },
    );
    final StringBuffer out = StringBuffer();
    final Future<void> drained = Future.wait(<Future<void>>[
      p.stdout.transform(utf8.decoder).forEach(out.write),
      p.stderr.transform(utf8.decoder).forEach(out.write),
    ]);
    int? early;
    unawaited(p.exitCode.then((int c) => early = c));
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(early, isNull, reason: '锁被别的进程拿着时 link 必须等：$out');
    expect(
      FileSystemEntity.typeSync('$a/$kLinkDir/foo', followLinks: false),
      FileSystemEntityType.notFound,
    );
    held.closeSync();
    expect(await p.exitCode, 0, reason: '$out');
    await drained;
    expect(checkLinks(env(a, <String>[])), isEmpty);
    expect(
      File('$a/$kLinkDir/foo/lib/foo.dart').readAsStringSync(),
      'int answer() => 42;\n',
    );
  });

  test('pubCacheResidue（check 诊断的判据）：缓存里与补丁逐字相同的文件才算，heal 后清零', () async {
    seedPristineCache();
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final PatchedPubEnv e = env(a, <String>[]);
    expect(pubCacheResidue(e), isEmpty);
    // 旧 apply-patches 的做法：把补丁 cp 进 pub cache。
    File(
      '${fooInCache()}/lib/foo.dart',
    ).writeAsStringSync('int answer() => 42;\n');
    expect(
      pubCacheResidue(e).map((String p) => p.replaceAll(r'\', '/')),
      <String>['${fooInCache()}/lib/foo.dart'.replaceAll(r'\', '/')],
    );
    await healPubCache(e);
    expect(pubCacheResidue(e), isEmpty);
  });

  test('store gc：清被杀进程的 .tmp 残骸、没有 checkout 再链的闲置条目；在用的、新的不动', () async {
    final List<String> log = <String>[];
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final String b = checkout(
      'b',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 43;\n'},
    );
    // GC follows registered link targets, not independent checkout copies.
    await linkAll(env(a, log, copy: false));
    await linkAll(env(b, log, copy: false));
    final String entryA = linkTarget(a);
    final String entryB = linkTarget(b);
    expect(entryA, isNot(entryB));
    final String store = '${tmp.path}/store';
    final DateTime now = DateTime.now();
    final Directory killed = Directory(
      '$store/.tmp/foo-1.0.0-0123456789abcdef-4242-'
      '${now.subtract(const Duration(hours: 3)).microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    File('${killed.path}/lib/foo.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('half');
    final Directory building = Directory(
      '$store/.tmp/foo-1.0.0-0123456789abcdef-4243-${now.microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    // 损坏的登记文件（不是 UTF-8）：丢掉它，gc 照常跑完，不让 sync 崩。
    final File damaged = File('$store/refs/ffffffffffffffff')
      ..writeAsBytesSync(<int>[0xff, 0xfe, 0x00, 0xc3]);
    // b 这个 checkout 被删了（先删链接，别顺着 junction 删进 store）。
    Link('$b/$kLinkDir/foo').deleteSync();
    Directory(b).deleteSync(recursive: true);

    gcStore(env(a, log), now: now);
    expect(killed.existsSync(), isFalse, reason: '超时的 .tmp 是被杀进程留下的');
    expect(building.existsSync(), isTrue, reason: '正在建的 .tmp 不能动');
    expect(damaged.existsSync(), isFalse, reason: '读不出路径的登记直接丢掉');
    expect(Directory(entryB).existsSync(), isTrue, reason: '刚用过的条目先留着');

    gcStore(env(a, log), now: now.add(const Duration(days: 15)));
    expect(Directory(entryB).existsSync(), isFalse, reason: '没人链、闲置过期');
    expect(Directory(entryA).existsSync(), isTrue, reason: 'a 还链着它');
    expect(linkTarget(a), entryA);
    expect(checkLinks(env(a, log, copy: false)), isEmpty);
    expect(File('$entryA/lib/foo.dart').existsSync(), isTrue);
    expect(
      File('$store/archives/foo-1.0.0.tar.gz').existsSync(),
      isTrue,
      reason: '还有条目由它建成',
    );
    expect(
      Directory('$store/refs').listSync().length,
      1,
      reason: '已删的 checkout 的登记跟着清掉',
    );
    // 被回收的条目若还有人要，下次 link 重建。
    final String c = checkout(
      'c',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 43;\n'},
    );
    await linkAll(env(c, log));
    expect(checkoutEntry(c), entryB);
    expect(
      File('$c/$kLinkDir/foo/lib/foo.dart').readAsStringSync(),
      'int answer() => 43;\n',
    );
  });

  test('下载卡住：无进展超时即失败，临时目录清掉，不留条目', () async {
    stallArchive = true;
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final Stopwatch sw = Stopwatch()..start();
    await expectLater(
      linkAll(env(a, <String>[], stall: const Duration(seconds: 1))),
      throwsA(
        isA<PatchedPubException>().having(
          (PatchedPubException e) => e.message,
          'message',
          contains('no progress'),
        ),
      ),
    );
    expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
    final String store = '${tmp.path}/store';
    expect(Directory('$store/.tmp').listSync(), isEmpty);
    expect(
      Directory(store).listSync().whereType<Directory>().where(
        (Directory d) => d.path.contains('foo-1.0.0-'),
      ),
      isEmpty,
    );
  });

  test('缺清单（没走完校验）的条目不算数：check 报不完整，link 按同一个键重建', () async {
    final List<String> log = <String>[];
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    // A missing store manifest invalidates a link, not a complete copy.
    await linkAll(env(a, log, copy: false));
    final String entry = linkTarget(a);
    final String key = entry.split('/').last;
    expect(entryComplete(Directory(entry), key), isTrue);
    expect(
      File('$a/$kLinkDir/$kLinkDirReadme').readAsStringSync(),
      contains('bash ci/apply-patches.sh'),
      reason: 'pub 只报找不到包，链接目录里要有修法',
    );
    // 一个被打断的构建：少文件、没有清单。
    File('$entry/$kEntryManifest').deleteSync();
    File('$entry/lib/src/util.dart').deleteSync();
    expect(
      checkLinks(env(a, log, copy: false)),
      contains(contains('incomplete')),
    );
    await linkAll(env(a, log));
    expect(checkoutEntry(a), entry);
    expect(entryComplete(Directory(entry), key), isTrue);
    expect(
      File('$a/$kLinkDir/foo/lib/src/util.dart').readAsStringSync(),
      'int util() => 2;\n',
    );
    expect(checkLinks(env(a, log)), isEmpty);
    expect(
      Directory('$a/$kLinkDir').listSync().map((FileSystemEntity e) => e.path),
      hasLength(2),
      reason: '链接与 README，旧链接清理不删 README',
    );
  });

  test('store gc：属主进程活着的临时构建不清（再老也不清），属主没了才清', () async {
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final String store = '${tmp.path}/store';
    final File script = File('${tmp.path}/owner_child.dart')
      ..writeAsStringSync('''
import 'dart:io';
import '${File('tool/patched_pub.dart').absolute.uri}';
Future<void> main(List<String> a) async {
  final PatchedPubEnv env = PatchedPubEnv(
    repoRoot: a[0], pubCache: a[1], store: a[2], hostedUrl: 'http://127.0.0.1:9');
  final OwnedTemp o = OwnedTemp.create(env, 'foo-1.0.0-0123456789abcdef');
  File('\${o.dir.path}/half').writeAsStringSync('x');
  stdout.writeln(o.dir.path);
  await stdin.first;
}
''');
    final Process p = await Process.start(dartExe(), <String>[
      script.path,
      a,
      cacheDir(),
      store,
    ]);
    final StringBuffer err = StringBuffer();
    unawaited(p.stderr.transform(utf8.decoder).forEach(err.write));
    final String dir =
        (await p.stdout
                .transform(utf8.decoder)
                .transform(const LineSplitter())
                .first)
            .trim();
    expect(Directory(dir).existsSync(), isTrue, reason: '$err');
    // 远超「1 小时」：只看时间的话这里就删了。
    final DateTime later = DateTime.now().add(const Duration(days: 2));
    gcStore(env(a, <String>[]), now: later);
    expect(Directory(dir).existsSync(), isTrue, reason: '属主进程还活着（还在下载）');
    p.kill(ProcessSignal.sigkill);
    await p.exitCode;
    // Windows 在进程结束后异步释放它的文件锁（LockFileEx 文档：取决于系统资源），
    // 所以这里给几秒让锁落地；gc 自己从不等，下次 sync 再看。
    await untilReal(
      () {
        gcStore(env(a, <String>[]), now: later);
        return !Directory(dir).existsSync();
      },
      what: '属主被杀，残骸要清',
      interval: const Duration(milliseconds: 100),
    );
    expect(File('$dir$kOwnerSuffix').existsSync(), isFalse);
  });

  test('heal 持 store 共享锁：gc 拿着独占锁时 heal 等它放开，不和删除撞上', () async {
    seedPristineCache();
    final String a = checkout(
      'a',
      patch: <String, String>{'lib/foo.dart': 'int answer() => 42;\n'},
    );
    final String store = '${tmp.path}/store';
    Directory(store).createSync(recursive: true);
    final RandomAccessFile held = File(
      '$store/.gc.lock',
    ).openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
    final Process p = await Process.start(
      dartExe(),
      <String>['tool/patched_pub.dart', 'heal', '--repo=$a'],
      environment: <String, String>{
        'PUB_CACHE': cacheDir(),
        'FUSHI_PATCHED_PUB_STORE': store,
        'PUB_HOSTED_URL': hosted,
      },
    );
    final StringBuffer out = StringBuffer();
    final Future<void> drained = Future.wait(<Future<void>>[
      p.stdout.transform(utf8.decoder).forEach(out.write),
      p.stderr.transform(utf8.decoder).forEach(out.write),
    ]);
    int? early;
    unawaited(p.exitCode.then((int c) => early = c));
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(early, isNull, reason: 'gc 持独占锁时 heal 必须等：$out');
    held.closeSync();
    expect(await p.exitCode, 0, reason: '$out');
    await drained;
  });

  test('store 不许放进 pub cache 里', () {
    expect(
      () => PatchedPubEnv(
        repoRoot: tmp.path,
        pubCache: cacheDir(),
        store: '${cacheDir()}/fushi-patched',
        hostedUrl: hosted,
      ),
      throwsA(isA<PatchedPubException>()),
    );
  });
}

/// 最小 ustar 写入器（[paxPaths] 里的路径额外用 pax `path=` 记录）。
Uint8List _tar(
  Map<String, List<int>> files, {
  Set<String> executables = const <String>{},
  Set<String> paxPaths = const <String>{},
}) {
  final BytesBuilder out = BytesBuilder();
  void header(String name, int size, int type, {int mode = 420}) {
    final Uint8List h = Uint8List(512);
    void put(int off, int len, String s) {
      final List<int> b = utf8.encode(s);
      h.setRange(off, off + min(len, b.length), b);
    }

    String prefix = '';
    String base = name;
    if (utf8.encode(name).length > 100) {
      final int cut = name.lastIndexOf('/', min(154, name.length - 1));
      prefix = name.substring(0, cut);
      base = name.substring(cut + 1);
    }
    put(0, 100, base);
    put(100, 8, '${mode.toRadixString(8).padLeft(7, '0')}\x00');
    put(108, 8, '0000000\x00');
    put(116, 8, '0000000\x00');
    put(124, 12, '${size.toRadixString(8).padLeft(11, '0')}\x00');
    put(136, 12, '00000000000\x00');
    h[156] = type;
    put(257, 6, 'ustar\x00');
    put(263, 2, '00');
    put(345, 155, prefix);
    h.fillRange(148, 156, 0x20);
    final int sum = h.fold(0, (int a, int b) => a + b);
    put(148, 8, '${sum.toRadixString(8).padLeft(6, '0')}\x00 ');
    out.add(h);
  }

  void body(List<int> data) {
    out.add(data);
    final int pad = (512 - data.length % 512) % 512;
    out.add(Uint8List(pad));
  }

  files.forEach((String name, List<int> data) {
    if (paxPaths.contains(name)) {
      final String rec0 = ' path=$name\n';
      int len = rec0.length + 2;
      while ('$len$rec0'.length != len) {
        len = '$len$rec0'.length;
      }
      final List<int> pax = utf8.encode('$len$rec0');
      header('PaxHeader', pax.length, 0x78);
      body(pax);
      header(
        'x',
        data.length,
        0x30,
        mode: executables.contains(name) ? 493 : 420,
      );
    } else {
      header(
        name,
        data.length,
        0x30,
        mode: executables.contains(name) ? 493 : 420,
      );
    }
    body(data);
  });
  out.add(Uint8List(1024));
  return out.takeBytes();
}

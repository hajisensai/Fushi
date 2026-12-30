// Contract for fushi/tool/worktree_seed/hook_needs.dart and hook_fetch.dart:
// what the build hooks would download is found from the resolved packages, and
// downloading it ends with the file or a reason, never with a wait (BUG-6945).

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/worktree_seed/hook_downloads.dart';
import '../../tool/worktree_seed/hook_fetch.dart';
import '../../tool/worktree_seed/hook_needs.dart';
import '../../tool/worktree_seed/worktree_env.dart';

void main() {
  final String repo = gitTopLevel(Directory.current.path);
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('hook_fetch_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A checkout with this one's resolved packages and nothing downloaded.
  String bare() {
    final String root = p.join(tmp.path, 'root');
    Directory(p.join(root, '.dart_tool')).createSync(recursive: true);
    for (final String f in <String>['package_graph', 'package_config']) {
      File(
        p.join(repo, '.dart_tool', '$f.json'),
      ).copySync(p.join(root, '.dart_tool', '$f.json'));
    }
    return root;
  }

  test('the packages in use are read: every host has both files, pinned', () {
    final String root = bare();
    for (final Abi abi in <Abi>[
      Abi.linuxX64,
      Abi.linuxArm64,
      Abi.macosX64,
      Abi.macosArm64,
      Abi.windowsX64,
      Abi.windowsArm64,
    ]) {
      final List<HookNeed> needs = missingHookDownloads(
        root: root,
        packageDir: p.join(repo, 'packages', 'fushi_engine'),
        abi: abi,
      );
      expect(needs, hasLength(2), reason: '$abi');
      for (final HookNeed n in needs) {
        expect(isHookDownloadPath(n.rel), isTrue, reason: n.rel);
        expect(n.url.host, 'github.com');
      }
      expect(
        kPdfiumSha256.keys,
        contains(needs.first.rel.substring('pdfium_dart/build/'.length)),
      );
    }
  });

  test('only what the package reaches, and only what is not there', () {
    final String root = bare();
    List<String> needs(String package) => <String>[
      for (final HookNeed n in missingHookDownloads(
        root: root,
        packageDir: p.join(repo, 'packages', package),
        abi: Abi.linuxX64,
      ))
        n.rel,
    ];
    expect(needs('fushi_cli'), isEmpty);
    expect(needs('fushi_core').single, startsWith('sqlite3/'));
    final List<String> engine = needs('fushi_engine');
    File(p.join(hookSharedRoot(root), engine.first))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    expect(needs('fushi_engine'), <String>[engine.last]);
  });

  group('a download', () {
    late HttpServer server;
    late void Function(HttpResponse) reply;
    final List<int> library = utf8.encode('library');
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest r) => reply(r.response));
    });
    tearDown(() => server.close(force: true));

    HookNeed need({String? member}) => HookNeed(
      rel: member == null
          ? 'sqlite3/build/download-'
                '${sha256.convert(library).toString().substring(0, 8)}/lib.so'
          : 'pdfium_dart/build/chromium_1/linux-x64/libpdfium.so',
      url: Uri.parse('http://127.0.0.1:${server.port}/x'),
      member: member,
    );
    Future<String?> fetch(HookNeed n) => fetchHookDownload(
      n,
      targetShared: p.join(tmp.path, 'target'),
      cacheRoot: p.join(tmp.path, 'cache'),
      silence: const Duration(seconds: 1),
      pins: <String, String>{
        'chromium_1/linux-x64/libpdfium.so': sha256.convert(library).toString(),
      },
    );
    List<String> files() => <String>[
      for (final FileSystemEntity e in tmp.listSync(recursive: true))
        if (e is File) e.path,
    ];

    test('lands in the worktree and the machine cache', () async {
      reply = (HttpResponse r) => r
        ..add(library)
        ..close();
      expect(await fetch(need()), isNull);
      final List<int> tgz = GZipCodec().encode(
        TarEncoder().encode(
          Archive()
            ..addFile(ArchiveFile('lib/libpdfium.so', library.length, library)),
        ),
      );
      reply = (HttpResponse r) => r
        ..add(tgz)
        ..close();
      expect(await fetch(need(member: 'lib/libpdfium.so')), isNull);
      expect(files(), hasLength(4));
      for (final String f in files()) {
        expect(File(f).readAsBytesSync(), library, reason: f);
      }
    });

    test('that stalls, is refused or is not the file ends with why', () async {
      reply = (HttpResponse r) {};
      expect(await fetch(need()), contains('no data for 1 s'));
      reply = (HttpResponse r) {
        r
          ..contentLength = 100
          ..add(library)
          ..flush();
      };
      expect(await fetch(need()), contains('no data for 1 s'));
      reply = (HttpResponse r) => r
        ..statusCode = 403
        ..close();
      expect(await fetch(need()), 'HTTP 403');
      reply = (HttpResponse r) => r
        ..write('<html>')
        ..close();
      expect(await fetch(need()), contains('not the pinned one'));
      expect(files(), isEmpty);
    });
  });
}

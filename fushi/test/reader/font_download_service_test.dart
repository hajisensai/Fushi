/// [FontDownloadService]：从「自定义字体」页搬出来的文件层，页面与浏览器扩展字体
/// 端点共用。这里钉住：魔数嗅探、单文件落地命名、zip 解包（含 overrideName 挑
/// regular）、多源回退下载与「回的不是字体就换下一源」。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/font_download_service.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/utils/archive/archive_unpacker.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_sfnt.dart';

Uint8List _bytes(List<int> header, {int pad = 16}) =>
    Uint8List.fromList(<int>[...header, ...List<int>.filled(pad, 0x41)]);

final Uint8List kTtf = _bytes(<int>[0x00, 0x01, 0x00, 0x00]);
final Uint8List kOtf = _bytes(<int>[0x4F, 0x54, 0x54, 0x4F]);
final Uint8List kWoff = _bytes(<int>[
  0x77,
  0x4F,
  0x46,
  0x46,
  0x00,
  0x01,
  0x00,
  0x00,
]);
// WOFF1 包 CFF：flavor 是 'OTTO'，仍是 WOFF1（旧实现误判成 woff2）。
final Uint8List kWoffOtto = _bytes(<int>[
  0x77,
  0x4F,
  0x46,
  0x46,
  0x4F,
  0x54,
  0x54,
  0x4F,
]);
// 真正的 WOFF2 魔数是 'wOF2'（旧实现根本不认，WOFF2 直链一律被判非字体）。
final Uint8List kWoff2 = _bytes(<int>[
  0x77,
  0x4F,
  0x46,
  0x32,
  0x00,
  0x01,
  0x00,
  0x00,
]);
final Uint8List kTtc = _bytes(<int>[0x74, 0x74, 0x63, 0x66]);

// 上面是只有魔数的字节（魔数嗅探用）；导入 / 下载落地要过 FontFileHealth 的完整判定，
// 用结构合法的字体。
final Uint8List kGoodTtf = buildTestSfnt();
final Uint8List kGoodBold = buildTestSfnt(weight: 700);
final Uint8List kRealWoff2 = File(
  'test/fixtures/fonts/Roboto-Regular.woff2',
).readAsBytesSync();

Future<File> _write(Directory dir, String name, List<int> bytes) async {
  final File f = File(p.join(dir.path, name));
  await f.writeAsBytes(bytes);
  return f;
}

Uint8List _zipOf(Map<String, List<int>> entries, {String? password}) {
  final Archive archive = Archive();
  entries.forEach((String name, List<int> bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder(password: password).encode(archive)!);
}

/// 依次作答的口令来源（null = 取消）。
final class _AnswerPasswords implements ArchivePasswordProvider {
  _AnswerPasswords(this.answers);

  final List<String?> answers;
  final List<bool> previousWrong = <bool>[];

  @override
  Future<ArchivePasswordAnswer?> ask(ArchivePasswordRequest request) async {
    previousWrong.add(request.previousWrong);
    final String? answer = answers.isEmpty ? null : answers.removeAt(0);
    return answer == null ? null : ArchivePasswordAnswer(answer);
  }

  @override
  Future<void> forget(String fingerprint) async {}

  @override
  Future<void> remember(String fingerprint, String password) async {}

  @override
  Future<String?> remembered(String fingerprint) async => null;
}

void main() {
  late Directory tmp;
  late Directory fontsDir;
  late FontDownloadService service;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_font_dl_');
    fontsDir = Directory(p.join(tmp.path, 'custom_fonts'));
    service = FontDownloadService(fontsDir: fontsDir, dioFactory: () => Dio());
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  group('detectFontExtension', () {
    test('识别 ttf / otf / woff / woff2 / ttc', () async {
      final List<(String, Uint8List)> cases = <(String, Uint8List)>[
        ('.ttf', kTtf),
        ('.otf', kOtf),
        ('.woff', kWoff),
        ('.woff', kWoffOtto),
        ('.woff2', kWoff2),
        ('.ttc', kTtc),
      ];
      for (int i = 0; i < cases.length; i++) {
        final (String ext, Uint8List bytes) = cases[i];
        final File f = await _write(tmp, 'probe$i.bin', bytes);
        expect(
          await FontDownloadService.detectFontExtension(f),
          ext,
          reason: 'case $i → $ext',
        );
      }
    });

    test('非字体 / 过短文件返回 null', () async {
      final File html = await _write(tmp, 'a.html', utf8.encode('<html>'));
      expect(await FontDownloadService.detectFontExtension(html), isNull);
      final File short = await _write(tmp, 'short', <int>[0x00, 0x01]);
      expect(await FontDownloadService.detectFontExtension(short), isNull);
      expect(await FontDownloadService.isValidFontFile(html), isFalse);
    });

    test('isZipFile 只认 PK\\x03\\x04', () async {
      final File zip = await _write(
        tmp,
        'a.zip',
        _zipOf(<String, List<int>>{'x.ttf': kTtf}),
      );
      expect(await FontDownloadService.isZipFile(zip), isTrue);
      final File ttf = await _write(tmp, 'a.ttf', kTtf);
      expect(await FontDownloadService.isZipFile(ttf), isFalse);
    });
  });

  group('importFile', () {
    test('单字体文件复制为 <name>_<epochMs><ext>', () async {
      final File src = await _write(tmp, 'KleeOne-Regular.ttf', kGoodTtf);
      final List<ImportedFontFile> out = await service.importFile(
        src,
        fileName: 'KleeOne-Regular.ttf',
      );
      expect(out, hasLength(1));
      expect(out.single.name, 'KleeOne-Regular');
      final String base = p.basename(out.single.path);
      expect(
        RegExp(r'^KleeOne-Regular_\d+\.ttf$').hasMatch(base),
        isTrue,
        reason: base,
      );
      expect(p.dirname(out.single.path), fontsDir.path);
      expect(await File(out.single.path).readAsBytes(), kGoodTtf);
      // 源文件不动。
      expect(await src.exists(), isTrue);
    });

    test('overrideName 决定显示名；无扩展名文件按魔数定扩展名', () async {
      final File src = await _write(tmp, 'download', kRealWoff2);
      final List<ImportedFontFile> out = await service.importFile(
        src,
        fileName: 'download',
        overrideName: 'Klee One',
      );
      expect(out.single.name, 'Klee One');
      expect(p.extension(out.single.path), '.woff2');
    });

    test('zip 解出全部字体条目，忽略非字体条目', () async {
      final File zip = await _write(
        tmp,
        'pack.zip',
        _zipOf(<String, List<int>>{
          'Foo-Regular.ttf': kGoodTtf,
          'sub/Foo-Bold.otf': kGoodBold,
          'OFL.txt': utf8.encode('license'),
        }),
      );
      final List<ImportedFontFile> out = await service.importFile(
        zip,
        fileName: 'pack.zip',
      );
      expect(out.map((ImportedFontFile f) => f.name).toList(), <String>[
        'Foo-Regular',
        'Foo-Bold',
      ]);
      for (final ImportedFontFile f in out) {
        expect(await File(f.path).exists(), isTrue);
      }
    });

    test('zip + overrideName 只挑 regular/[wght] 那一份并按名落地', () async {
      final File zip = await _write(
        tmp,
        'pack.zip',
        _zipOf(<String, List<int>>{
          'Foo-Bold.ttf': kGoodBold,
          'Foo-Regular.ttf': kGoodTtf,
        }),
      );
      final List<ImportedFontFile> out = await service.importFile(
        zip,
        fileName: 'pack.zip',
        overrideName: 'Foo Bar',
      );
      expect(out, hasLength(1));
      expect(out.single.name, 'Foo Bar');
      expect(p.basename(out.single.path), startsWith('Foo Bar_'));
      expect(await File(out.single.path).readAsBytes(), kGoodTtf);
    });

    test('加密 zip 走统一解包点：口令错了重问，对了解出全部字体', () async {
      final File zip = await _write(
        tmp,
        'locked.zip',
        _zipOf(<String, List<int>>{
          'Foo-Regular.ttf': kGoodTtf,
          'sub/Foo-Bold.otf': kGoodBold,
          'OFL.txt': utf8.encode('license'),
        }, password: 'fushi-pw'),
      );
      final _AnswerPasswords passwords = _AnswerPasswords(<String?>[
        'wrong',
        'fushi-pw',
      ]);
      final FontDownloadService locked = FontDownloadService(
        fontsDir: fontsDir,
        dioFactory: () => Dio(),
        archiveUnpacker: ArchiveUnpacker(passwords: passwords),
      );
      final List<ImportedFontFile> out = await locked.importFile(
        zip,
        fileName: 'locked.zip',
      );
      expect(out.map((ImportedFontFile f) => f.name).toList(), <String>[
        'Foo-Regular',
        'Foo-Bold',
      ]);
      expect(passwords.previousWrong, <bool>[false, true]);
      expect(await File(out.first.path).readAsBytes(), kGoodTtf);
      expect(p.dirname(out.first.path), fontsDir.path);
    });

    test('加密 zip 取消口令框 → 抛解包异常，字体目录里什么都不落', () async {
      final File zip = await _write(
        tmp,
        'locked.zip',
        _zipOf(<String, List<int>>{
          'Foo-Regular.ttf': kGoodTtf,
        }, password: 'fushi-pw'),
      );
      final FontDownloadService locked = FontDownloadService(
        fontsDir: fontsDir,
        dioFactory: () => Dio(),
        archiveUnpacker: ArchiveUnpacker(
          passwords: _AnswerPasswords(<String?>[null]),
        ),
      );
      await expectLater(
        locked.importFile(zip, fileName: 'locked.zip'),
        throwsA(
          isA<ArchiveUnpackException>().having(
            (ArchiveUnpackException e) => e.failure,
            'failure',
            ArchiveUnpackFailure.passwordCancelled,
          ),
        ),
      );
      expect(
        fontsDir.existsSync() ? fontsDir.listSync() : <FileSystemEntity>[],
        isEmpty,
      );
    });

    test('既不是字体也不是压缩包 → 拒收（unsupportedFormat）', () async {
      final File junk = await _write(tmp, 'x.7z', utf8.encode('7z?'));
      await expectLater(
        service.importFile(junk, fileName: 'x.7z'),
        throwsA(
          isA<FontFileRejectedException>().having(
            (FontFileRejectedException e) => e.problem,
            'problem',
            FontFileProblem.unsupportedFormat,
          ),
        ),
      );
      expect(
        fontsDir.existsSync() ? fontsDir.listSync() : <FileSystemEntity>[],
        isEmpty,
      );
    });

    // BUG-6230：坏字体在落地时就被拒，不进字体库（以前照样登记，之后才在字体库里显示
    // 「无法加载」）。
    test('魔数对、结构坏的字体 → 拒收（undecodable），字体目录里不留文件', () async {
      final File src = await _write(tmp, 'Broken.ttf', kTtf);
      await expectLater(
        service.importFile(src, fileName: 'Broken.ttf'),
        throwsA(
          isA<FontFileRejectedException>()
              .having(
                (FontFileRejectedException e) => e.problem,
                'problem',
                FontFileProblem.undecodable,
              )
              .having(
                (FontFileRejectedException e) => e.fileName,
                'fileName',
                'Broken.ttf',
              ),
        ),
      );
      expect(fontsDir.listSync(), isEmpty);
    });

    test('WOFF2 压缩流坏了（容器头对）→ 完整解码后拒收', () async {
      final Uint8List broken = Uint8List.fromList(kRealWoff2);
      for (int i = broken.length ~/ 2; i < broken.length ~/ 2 + 256; i++) {
        broken[i] = 0xFF;
      }
      final File src = await _write(tmp, 'Broken.woff2', broken);
      await expectLater(
        service.importFile(src, fileName: 'Broken.woff2'),
        throwsA(isA<FontFileRejectedException>()),
      );
      expect(fontsDir.listSync(), isEmpty);
    });

    test('压缩包：坏条目跳过，好条目照常导入；全坏 → 拒收', () async {
      final File mixed = await _write(
        tmp,
        'mixed.zip',
        _zipOf(<String, List<int>>{
          'Foo-Regular.ttf': kGoodTtf,
          'Foo-Broken.ttf': kTtf,
        }),
      );
      final List<ImportedFontFile> out = await service.importFile(
        mixed,
        fileName: 'mixed.zip',
      );
      expect(out.map((ImportedFontFile f) => f.name).toList(), <String>[
        'Foo-Regular',
      ]);
      expect(fontsDir.listSync(), hasLength(1));

      final File allBad = await _write(
        tmp,
        'bad.zip',
        _zipOf(<String, List<int>>{'Foo-Broken.ttf': kTtf}),
      );
      await expectLater(
        service.importFile(allBad, fileName: 'bad.zip'),
        throwsA(isA<FontFileRejectedException>()),
      );
      expect(fontsDir.listSync(), hasLength(1));
    });

    test('压缩包 + overrideName 挑中的那份坏了 → 拒收', () async {
      final File zip = await _write(
        tmp,
        'pack.zip',
        _zipOf(<String, List<int>>{'Foo-Regular.ttf': kTtf}),
      );
      await expectLater(
        service.importFile(zip, fileName: 'pack.zip', overrideName: 'Foo'),
        throwsA(isA<FontFileRejectedException>()),
      );
      expect(fontsDir.listSync(), isEmpty);
    });
  });

  group('download', () {
    late HttpServer server;
    late String base;
    final List<String> hits = <String>[];

    setUp(() async {
      hits.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((HttpRequest req) async {
        hits.add(req.uri.path);
        switch (req.uri.path) {
          case '/html':
            req.response.headers.contentType = ContentType.html;
            req.response.write('<html>not a font</html>');
          case '/missing':
            req.response.statusCode = HttpStatus.notFound;
          case '/font.ttf':
            req.response.headers.contentType = ContentType('font', 'ttf');
            req.response.add(kGoodTtf);
          case '/broken.ttf':
            req.response.headers.contentType = ContentType('font', 'ttf');
            req.response.add(kTtf);
          case '/pack.zip':
            req.response.headers.contentType = ContentType(
              'application',
              'zip',
            );
            req.response.add(
              _zipOf(<String, List<int>>{'Bar-Regular.ttf': kGoodTtf}),
            );
          default:
            req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });
    });

    tearDown(() async => server.close(force: true));

    test('HTML / 404 源被跳过，回退到真字体源', () async {
      final List<double?> progress = <double?>[];
      final FontDownloadResult r = await service.download(
        <String>['$base/html', '$base/missing', '$base/font.ttf'],
        overrideName: 'Klee One',
        onProgress: progress.add,
      );
      expect(r.error, isNull);
      expect(r.cancelled, isFalse);
      expect(r.files, hasLength(1));
      expect(r.files.single.name, 'Klee One');
      expect(p.extension(r.files.single.path), '.ttf');
      expect(await File(r.files.single.path).readAsBytes(), kGoodTtf);
      expect(hits, <String>['/html', '/missing', '/font.ttf']);
      // 每换一源先清一次进度。
      expect(progress.where((double? v) => v == null).length, 3);
      // 临时文件已清理，目录里只剩落地字体。
      expect(
        fontsDir.listSync().map((FileSystemEntity e) => p.basename(e.path)),
        isNot(contains(startsWith('_tmp_'))),
      );
    });

    test('全部源都不是字体 → error，且不落任何文件', () async {
      final FontDownloadResult r = await service.download(<String>[
        '$base/html',
        '$base/missing',
      ]);
      expect(r.error, isNotNull);
      expect(r.files, isEmpty);
      expect(r.succeeded, isFalse);
      // 源都答复了（HTML / 404）：不是「网络到不了」，不该提示配代理。
      expect(r.unreachable, isFalse);
      expect(fontsDir.listSync(), isEmpty);
    });

    // 反馈 f4ybrMM0mP：全部源连不上时要能区分出来（UI 据此提示配代理 / 手动导入），
    // 且把每个源的失败原因写进错误日志（以前只走 debugPrint，用户日志里无迹可查）。
    test('全部源连不上 → unreachable，并写错误日志', () async {
      final ServerSocket probe = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int deadPort = probe.port;
      await probe.close();
      final int before = ErrorLogService.instance.entries.length;

      final FontDownloadResult r = await service.download(<String>[
        'http://127.0.0.1:$deadPort/a.ttf',
      ]);

      expect(r.error, isNotNull);
      expect(r.unreachable, isTrue);
      expect(r.files, isEmpty);
      final List<ErrorLogEntry> added = ErrorLogService.instance.entries
          .skip(before)
          .toList();
      expect(
        added.where(
          (ErrorLogEntry e) =>
              e.source == 'FontDownloadService.download' &&
              e.error.contains('127.0.0.1:$deadPort'),
        ),
        isNotEmpty,
      );
    });

    test('zip 源按 overrideName 解出一份', () async {
      final FontDownloadResult r = await service.download(<String>[
        '$base/pack.zip',
      ], overrideName: 'Bar');
      expect(r.succeeded, isTrue);
      expect(r.files.single.name, 'Bar');
      expect(p.basename(r.files.single.path), startsWith('Bar_'));
    });

    test('下载到的字体坏了 → error + rejected，不落地', () async {
      final FontDownloadResult r = await service.download(<String>[
        '$base/broken.ttf',
      ]);
      expect(r.files, isEmpty);
      expect(r.error, isNotNull);
      expect(r.rejected?.problem, FontFileProblem.undecodable);
      expect(fontsDir.listSync(), isEmpty);
    });

    test('取消 → cancelled，不报错不落地', () async {
      final CancelToken token = CancelToken()..cancel();
      final FontDownloadResult r = await service.download(<String>[
        '$base/font.ttf',
      ], cancelToken: token);
      expect(r.cancelled, isTrue);
      expect(r.error, isNull);
      expect(r.files, isEmpty);
    });
  });
}

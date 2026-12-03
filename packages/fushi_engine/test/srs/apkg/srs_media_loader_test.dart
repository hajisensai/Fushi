// 导入时媒体的读 / 解压 / zstd / SHA-1 在后台 worker 里做（BUG-5752）。
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';
import 'package:fushi_engine/srs/apkg/srs_media_loader.dart';
import 'package:fushi_engine/srs/apkg/srs_media_source.dart';
import 'package:fushi_engine/srs/apkg/srs_zip_file_reader.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';

/// 假 zstd：帧 = 魔数 + 原文；魔数后第一个字节是 0xFF 时当坏数据（返回 null）。顶层函数，可发送给 worker。
Uint8List? _fakeZstd(Uint8List d) =>
    d.length > 4 && d[4] == 0xFF ? null : Uint8List.sublistView(d, 4);

Uint8List _zstdFrame(List<int> payload) =>
    Uint8List.fromList(<int>[0x28, 0xB5, 0x2F, 0xFD, ...payload]);

Uint8List? _exitDuringDecode(Uint8List bytes) => Isolate.exit();

SrsZstdDecoder _unsendableDecoder(ReceivePort port) => (Uint8List bytes) {
  port.close();
  return bytes;
};

SrsZstdDecoder _reportingDecoder(SendPort reply) => (Uint8List bytes) {
  reply.send(Isolate.current);
  return _fakeZstd(bytes);
};

Future<void> _startUnclosedLoader((String, SendPort) boot) async {
  final (String path, SendPort reply) = boot;
  final SrsMediaLoader loader = SrsMediaLoader(
    SrsZipMediaSource(path, srsReadZipIndex(path)),
    _reportingDecoder(reply),
    workers: 1,
  );
  await loader.load('a.bin', '0');
}

String _sha1(List<int> b) => sha1.convert(b).toString();

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_media_loader_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// 写一个 zip 文件，返回它的条目来源。
  SrsZipMediaSource zipOf(Map<String, List<int>> entries) {
    final Archive a = Archive();
    entries.forEach((String name, List<int> data) {
      a.addFile(ArchiveFile(name, data.length, data));
    });
    final File f = File(p.join(tmp.path, 'pkg.apkg'))
      ..writeAsBytesSync(ZipEncoder().encode(a)!);
    return SrsZipMediaSource(f.path, srsReadZipIndex(f.path));
  }

  test('zip 条目：worker 里解压 / 解 zstd / 算哈希；没有的条目返回 null', () async {
    final List<int> text = utf8.encode('hello ' * 5000);
    final List<int> payload = List<int>.generate(3000, (int i) => i * 7 & 0xff);
    final SrsMediaLoader loader = SrsMediaLoader(
      zipOf(<String, List<int>>{'0': text, '1': _zstdFrame(payload)}),
      _fakeZstd,
      workers: 2,
    );
    try {
      final SrsLoadedMedia a = (await loader.load('a.txt', '0'))!;
      expect(a.bytes, text);
      expect(a.sha1, _sha1(text));
      final SrsLoadedMedia b = (await loader.load('b.bin', '1'))!;
      expect(b.bytes, payload);
      expect(b.sha1, _sha1(payload));
      expect(await loader.load('c.png', '9'), isNull);
    } finally {
      await loader.close();
    }
  });

  test('坏 zstd 数据按包损坏报错，池子照常处理后面的请求', () async {
    final SrsMediaLoader loader = SrsMediaLoader(
      zipOf(<String, List<int>>{
        '0': _zstdFrame(<int>[0xFF, 1, 2]),
        '1': <int>[1, 2, 3],
      }),
      _fakeZstd,
      workers: 1,
    );
    try {
      await expectLater(
        loader.load('bad.mp3', '0'),
        throwsA(
          isA<SrsImportException>()
              .having(
                (SrsImportException e) => e.code,
                'code',
                SrsImportException.corrupt,
              )
              .having(
                (SrsImportException e) => e.message,
                'message',
                contains('bad.mp3'),
              ),
        ),
      );
      expect((await loader.load('ok.bin', '1'))!.bytes, <int>[1, 2, 3]);
    } finally {
      await loader.close();
    }
  });

  test('并发请求分给多个 worker，结果各归各', () async {
    final Map<String, List<int>> entries = <String, List<int>>{
      for (int i = 0; i < 64; i++)
        '$i': List<int>.generate(500 + i * 37, (int j) => (i * 31 + j) & 0xff),
    };
    final SrsMediaLoader loader = SrsMediaLoader(
      zipOf(entries),
      _fakeZstd,
      workers: 3,
    );
    try {
      final List<SrsLoadedMedia?> got = await Future.wait(
        <Future<SrsLoadedMedia?>>[
          for (int i = 0; i < 64; i++) loader.load('m$i', '$i'),
        ],
      );
      for (int i = 0; i < 64; i++) {
        expect(got[i]!.bytes, entries['$i'], reason: 'entry $i');
        expect(got[i]!.sha1, _sha1(entries['$i']!), reason: 'entry $i');
      }
    } finally {
      await loader.close();
    }
  });

  test('起池时并发关闭会等待全部已接收读取，完成后可立即删除包', () async {
    final SrsZipMediaSource source = zipOf(<String, List<int>>{
      '0': <int>[1, 2, 3],
    });
    final SrsMediaLoader loader = SrsMediaLoader(source, _fakeZstd, workers: 2);
    final List<Future<SrsLoadedMedia?>> reads = <Future<SrsLoadedMedia?>>[
      for (int i = 0; i < 8; i++) loader.load('a.bin', '0'),
    ];
    final Future<void> closing = loader.close();
    expect(identical(closing, loader.close()), isTrue);
    await expectLater(loader.load('late.bin', '0'), throwsStateError);
    await closing;
    File(source.path).deleteSync();
    for (final Future<SrsLoadedMedia?> read in reads) {
      expect((await read)!.bytes, <int>[1, 2, 3]);
    }
  });

  test('worker 在处理请求时退出：各在途读取和后续读取都收到错误，关闭完成', () async {
    final SrsMediaLoader loader = SrsMediaLoader(
      SrsMemoryMediaSource(<String, Uint8List>{
        '0': _zstdFrame(<int>[1]),
      }),
      _exitDuringDecode,
      workers: 1,
    );
    final List<Future<void>> results = <Future<void>>[
      for (int i = 0; i < 3; i++)
        expectLater(loader.load('a.bin', '0'), throwsStateError),
    ];
    await Future.wait(results);
    await expectLater(loader.load('b.bin', '0'), throwsStateError);
    await loader.close();
  });

  test('所有者 isolate 被终止时，已打开 ZIP 的 worker 随它退出', () async {
    final SrsZipMediaSource source = zipOf(<String, List<int>>{
      '0': _zstdFrame(<int>[1]),
    });
    final ReceivePort ready = ReceivePort();
    final ReceivePort exited = ReceivePort();
    final ReceivePort ping = ReceivePort();
    addTearDown(ready.close);
    addTearDown(exited.close);
    addTearDown(ping.close);
    final Isolate owner = await Isolate.spawn(_startUnclosedLoader, (
      source.path,
      ready.sendPort,
    ));
    addTearDown(() => owner.kill(priority: Isolate.immediate));
    final Isolate worker = await ready.first as Isolate;
    worker.addOnExitListener(exited.sendPort);
    // ping 在登记退出监听之后处理，确保测试能收到 worker 的退出通知。
    worker.ping(ping.sendPort);
    await ping.first;
    owner.kill(priority: Isolate.immediate);
    await exited.first;
    File(source.path).deleteSync();
  });

  test('起池失败也会完成关闭', () async {
    final ReceivePort port = ReceivePort();
    addTearDown(port.close);
    final SrsMediaLoader loader = SrsMediaLoader(
      const SrsMemoryMediaSource(<String, Uint8List>{}),
      _unsendableDecoder(port),
    );
    final Future<void> read = expectLater(
      loader.load('a.bin', '0'),
      throwsArgumentError,
    );
    await loader.close();
    await read;
  });

  test('本机 Anki 媒体目录：越界名字不读；关闭后再取报错', () async {
    final Directory media = Directory(p.join(tmp.path, 'collection.media'))
      ..createSync();
    File(p.join(media.path, 'a.png')).writeAsBytesSync(<int>[4, 5, 6]);
    File(p.join(tmp.path, 'secret.txt')).writeAsBytesSync(<int>[9]);
    final SrsMediaLoader loader = SrsMediaLoader(
      SrsFolderMediaSource(media.path),
      _fakeZstd,
      workers: 1,
    );
    final SrsLoadedMedia a = (await loader.load('a.png', 'a.png'))!;
    expect(a.bytes, <int>[4, 5, 6]);
    expect(a.sha1, _sha1(<int>[4, 5, 6]));
    expect(await loader.load('../secret.txt', '../secret.txt'), isNull);
    expect(await loader.load('missing.png', 'missing.png'), isNull);
    await loader.close();
    expect(() => loader.load('a.png', 'a.png'), throwsStateError);
  });

  test('没取过媒体的池子不起 worker，关闭也不出错', () async {
    final SrsMediaLoader loader = SrsMediaLoader(
      const SrsMemoryMediaSource(<String, Uint8List>{}),
      _fakeZstd,
    );
    await loader.close();
  });

  test('storeHashed：已存在的同名文件按字节核对，内容坏了（长度相同）就重写', () async {
    final SrsMediaStore store = SrsMediaStore(Directory(p.join(tmp.path, 'm')));
    final Uint8List bytes = Uint8List.fromList(
      List<int>.generate(1001, (int i) => i & 0xff),
    );
    final String digest = _sha1(bytes);
    final String name = await store.storeHashed('x.png', bytes, digest);
    expect(name, '$digest.png');
    final File f = File(p.join(store.root.path, name));
    expect(f.readAsBytesSync(), bytes);

    // 断电留下的坏文件：名字对、长度对、内容不对。
    final Uint8List broken = Uint8List.fromList(bytes)..[997] ^= 0xff;
    f.writeAsBytesSync(broken);
    expect(await store.storeHashed('x.png', bytes, digest), name);
    expect(f.readAsBytesSync(), bytes);

    // 内容对：复用，刷新修改时间。
    final DateTime old = DateTime.now().subtract(const Duration(days: 30));
    f.setLastModifiedSync(old);
    expect(await store.storeHashed('x.png', bytes, digest), name);
    expect(f.lastModifiedSync().isAfter(old), isTrue);

    // 未对齐的视图同样逐字节比对。
    final Uint8List padded = Uint8List(bytes.length + 3)..setAll(3, bytes);
    final Uint8List view = Uint8List.sublistView(padded, 3);
    f.writeAsBytesSync(broken);
    expect(await store.storeHashed('x.png', view, digest), name);
    expect(f.readAsBytesSync(), bytes);
  });

  test('守卫：导入流程不在调用方 isolate 上读媒体 / 算哈希（经 SrsMediaLoader）', () {
    final String src = File(
      'lib/srs/apkg/srs_apkg_import.dart',
    ).readAsStringSync();
    expect(src, isNot(contains('sha1.convert(')));
    final int start = src.indexOf('Future<String> _storeMedia(String name)');
    expect(start, greaterThan(0));
    final String body = src.substring(start, src.indexOf('\n  }\n', start));
    expect(body, contains('media.load('));
    expect(body, isNot(contains('mediaBytes(')));
    // 共享样式（少量小文件）是唯一还在调用方 isolate 上读包内文件的地方。
    expect(
      RegExp(r'pkg\.mediaBytes\(').allMatches(src).length,
      1,
      reason: 'only _inlinePackagedStyles may read media on the caller isolate',
    );
  });
}

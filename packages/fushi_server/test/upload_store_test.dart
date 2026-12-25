import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fushi_server/src/admin/upload_store.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 真文件，只有改名失败（磁盘 / 权限在最后一刻出错）。用不到的方法不接。
class _RenameFails implements File {
  _RenameFails(this._file);

  final File _file;

  @override
  String get path => _file.path;

  @override
  Directory get parent => _file.parent;

  @override
  Future<bool> exists() => _file.exists();

  @override
  Future<int> length() => _file.length();

  @override
  Future<File> delete({bool recursive = false}) async {
    await _file.delete(recursive: recursive);
    return this;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _file.open(mode: mode);

  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => _file.openWrite(mode: mode, encoding: encoding);

  @override
  Future<File> rename(String newPath) async =>
      throw FileSystemException('rename failed', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory tmp;
  late LibraryRootConfig lib;
  late UploadStore store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_upload_');
    lib = LibraryRootConfig(id: 'l', path: p.join(tmp.path, 'lib'));
    store = UploadStore(
      ledgerFile: File(p.join(tmp.path, 'ledger.json')),
      quotaBytes: () => 1000,
    );
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  Stream<List<int>> bytes(String s) => Stream<List<int>>.value(utf8.encode(s));

  test('路径穿越被拒', () {
    expect(
      () => UploadStore.resolveTarget(lib, '../x.mkv'),
      throwsA(isA<UploadRejected>()),
    );
    expect(
      () => UploadStore.resolveTarget(lib, 'a/../../x.mkv'),
      throwsA(isA<UploadRejected>()),
    );
    expect(
      () => UploadStore.resolveTarget(lib, '/abs.mkv'),
      throwsA(isA<UploadRejected>()),
    );
    expect(
      () => UploadStore.resolveTarget(lib, ''),
      throwsA(isA<UploadRejected>()),
    );
    expect(
      UploadStore.resolveTarget(lib, 'Season1/ep01.mkv'),
      p.normalize(p.join(lib.path, 'Season1', 'ep01.mkv')),
    );
  });

  test('无 Content-Length 的分块上传照样受配额约束（不得绕过）', () async {
    // 修复前配额只在 `declaredLength > 0` 时判：客户端不发 Content-Length
    // （declaredLength == 0）就整个跳过检查，写入循环又无上界，用量还只在
    // body 全部消费完之后才记账 —— 一次请求即可把库撑爆。
    final String target = UploadStore.resolveTarget(lib, 'big.bin');
    Stream<List<int>> unbounded() async* {
      for (int i = 0; i < 30; i++) {
        yield List<int>.filled(100, 0x41); // 合计 3000 > quota 1000
      }
    }

    await expectLater(
      store.putChunk(
        target: target,
        body: unbounded(),
        rangeStart: 0,
        total: null,
        declaredLength: 0, // 没有 Content-Length
      ),
      throwsA(isA<UploadRejected>()),
    );
    final File part = File('$target.part');
    final int onDisk = await part.exists() ? await part.length() : 0;
    expect(onDisk, lessThanOrEqualTo(1000), reason: '被拒的上传不得把 .part 留在超额状态');
  });

  test('声明长度撒谎时，按真实写入字节数拦下', () async {
    // declaredLength 是客户端说了算的，不能当配额的唯一判据。
    final String target = UploadStore.resolveTarget(lib, 'liar.bin');
    Stream<List<int>> tooMuch() async* {
      for (int i = 0; i < 30; i++) {
        yield List<int>.filled(100, 0x42);
      }
    }

    await expectLater(
      store.putChunk(
        target: target,
        body: tooMuch(),
        rangeStart: 0,
        total: null,
        declaredLength: 10, // 声明 10 字节，实际发 3000
      ),
      throwsA(isA<UploadRejected>()),
    );
  });

  test('分块追加，收齐后 .part 改名成目标', () async {
    final String target = UploadStore.resolveTarget(lib, 'a/b.txt');
    final ({int received, bool complete}) r1 = await store.putChunk(
      target: target,
      body: bytes('hello '),
      rangeStart: 0,
      total: 11,
      declaredLength: 6,
    );
    expect(r1, (received: 6, complete: false));
    expect(File('$target.part').existsSync(), isTrue);
    expect(File(target).existsSync(), isFalse);
    expect(await store.received(target), 6);

    final ({int received, bool complete}) r2 = await store.putChunk(
      target: target,
      body: bytes('world'),
      rangeStart: 6,
      total: 11,
      declaredLength: 5,
    );
    expect(r2, (received: 11, complete: true));
    expect(File('$target.part').existsSync(), isFalse);
    expect(File(target).readAsStringSync(), 'hello world');
    expect(await store.used(), 11);
  });

  test('偏移不匹配 409（客户端先 GET received 再续传）', () async {
    final String target = UploadStore.resolveTarget(lib, 'c.txt');
    await store.putChunk(
      target: target,
      body: bytes('abc'),
      rangeStart: 0,
      total: 6,
      declaredLength: 3,
    );
    expect(
      () => store.putChunk(
        target: target,
        body: bytes('xyz'),
        rangeStart: 1,
        total: 6,
        declaredLength: 3,
      ),
      throwsA(
        isA<UploadRejected>().having(
          (UploadRejected e) => e.status,
          'status',
          409,
        ),
      ),
    );
  });

  test('超配额 413，账本跨实例持久', () async {
    final String target = UploadStore.resolveTarget(lib, 'big.bin');
    expect(
      () => store.putChunk(
        target: target,
        body: bytes('x'),
        rangeStart: 0,
        total: 5000,
        declaredLength: 5000,
      ),
      throwsA(
        isA<UploadRejected>().having(
          (UploadRejected e) => e.status,
          'status',
          413,
        ),
      ),
    );
    await store.putChunk(
      target: target,
      body: bytes('12345'),
      rangeStart: 0,
      total: 5,
      declaredLength: 5,
    );
    final UploadStore again = UploadStore(
      ledgerFile: store.ledgerFile,
      quotaBytes: () => 1000,
    );
    expect(await again.used(), 5);
  });

  group('同一目标的并发上传（BUG-6488）', () {
    test('两路同时传完同一个文件：目标在，内容完整，旧文件不丢', () async {
      final String target = UploadStore.resolveTarget(lib, 'ep.mkv');
      await File(target).create(recursive: true);
      await File(target).writeAsString('old, different size');
      Future<({int received, bool complete})> put(Stream<List<int>> body) =>
          store.putChunk(
            target: target,
            body: body,
            rangeStart: 0,
            total: 5,
            declaredLength: 5,
          );
      // 正文开始被读 = 已经轮到它、过了偏移检查。a 先占住目标，b 再来。
      final Completer<void> aTurn = Completer<void>();
      final Completer<void> bTurn = Completer<void>();
      final StreamController<List<int>> a = StreamController<List<int>>(
        onListen: aTurn.complete,
      );
      final StreamController<List<int>> b = StreamController<List<int>>(
        onListen: bTurn.complete,
      );
      final Future<({int received, bool complete})> ra = put(a.stream);
      await aTurn.future;
      final Future<({int received, bool complete})> rb = put(b.stream);
      // 不排队的话 b 这时也过了偏移检查；排队的话它等到 a 结束。
      await Future.any(<Future<void>>[
        bTurn.future,
        Future<void>.delayed(const Duration(milliseconds: 200)),
      ]);
      a.add(utf8.encode('hello'));
      b.add(utf8.encode('hel'));
      expect(File(target).readAsStringSync(), 'old, different size');
      unawaited(a.close());
      expect(await ra, (received: 5, complete: true));
      expect(File(target).readAsStringSync(), 'hello');
      b.add(utf8.encode('lo'));
      unawaited(b.close());
      expect(await rb, (received: 5, complete: true));
      expect(File(target).readAsStringSync(), 'hello');
      expect(File('$target.part').existsSync(), isFalse);
    });

    // 同一个物理目标的几种写法；这台机器的文件系统不支持的写法不参与。
    List<String> spellings(String name) {
      Directory(p.join(lib.path, 'Show')).createSync(recursive: true);
      final List<String> out = <String>['Show/$name'];
      if (Directory(p.join(lib.path, 'SHOW')).existsSync()) {
        out.addAll(<String>['SHOW/$name', 'Show/${name.toUpperCase()}']);
      }
      final Link link = Link(p.join(lib.path, 'linked'));
      try {
        if (!link.existsSync()) link.createSync(p.join(lib.path, 'Show'));
        out.add('linked/$name');
      } on FileSystemException {
        // Windows 上没有建链接的权限。
      }
      return out;
    }

    for (int seed = 0; seed < 60; seed++) {
      test('打乱顺序：几路分块上传 / 中断 / 重来（seed $seed）', () async {
        final Random random = Random(seed);
        final List<int> content = List<int>.generate(
          1 + random.nextInt(40),
          (int i) => i,
        );
        final List<String> targets = <String>[
          for (final String s in spellings('ep.mkv'))
            UploadStore.resolveTarget(lib, s),
        ];
        final File real = File(targets.first);
        final bool hadOld = random.nextBool();
        if (hadOld) {
          await real.writeAsBytes(
            List<int>.filled(random.nextInt(60), 255),
            flush: true,
          );
        }
        // 上次收满、没来得及改名就被杀掉。
        if (random.nextInt(4) == 0) {
          await File('${targets.first}.part').writeAsBytes(content);
        }
        bool completed = false;
        // 客户端看到的是状态接口的数，不是盘上的真实长度。
        Future<int> received(String target) async =>
            (await store.status(target))['received']! as int;
        void check(String when) {
          if (hadOld || completed) {
            expect(real.existsSync(), isTrue, reason: '$when：目标不见了');
          }
          if (completed) {
            expect(real.readAsBytesSync(), content, reason: '$when：内容坏了');
          }
        }

        Future<void> pause() => random.nextInt(3) == 0
            ? Future<void>.delayed(Duration(microseconds: random.nextInt(900)))
            : Future<void>.value();
        Stream<List<int>> body(int from, int to, {int? abortAt}) async* {
          int at = from;
          while (at < to) {
            if (abortAt != null && at >= abortAt) {
              throw const SocketException('client went away');
            }
            await pause();
            final int next = min(to, at + 1 + random.nextInt(8));
            yield content.sublist(at, next);
            at = next;
          }
        }

        Future<void> client(int id) async {
          final String target = targets[random.nextInt(targets.length)];
          int offset = await received(target);
          if (offset >= content.length) offset = 0;
          for (int step = 0; step < 200; step++) {
            await pause();
            final int end = min(
              content.length,
              offset + 1 + random.nextInt(content.length),
            );
            final int? abortAt = random.nextInt(5) == 0
                ? offset + random.nextInt(end - offset)
                : null;
            try {
              final ({int received, bool complete}) r = await store.putChunk(
                target: target,
                body: body(offset, end, abortAt: abortAt),
                rangeStart: offset,
                total: content.length,
                declaredLength: 0,
              );
              if (r.complete) {
                completed = true;
                check('client $id 传完');
                return;
              }
              offset = r.received;
            } on UploadRejected catch (e) {
              expect(e.status, 409);
              offset = int.parse(
                RegExp(r'offset (\d+)').firstMatch(e.message)!.group(1)!,
              );
            } on SocketException {
              final int have = await received(target);
              offset = have < content.length ? have : 0;
            }
            check('client $id 第 $step 步');
          }
          fail('client $id 传不完');
        }

        await Future.wait(<Future<void>>[
          for (int i = 0; i < 2 + random.nextInt(3); i++) client(i),
        ]);
        check('全部结束');
      });
    }

    test('断了却没关的连接占不住目标：超时让出，已收的留着续传', () async {
      final String target = UploadStore.resolveTarget(lib, 'ep.mkv');
      final Completer<void> holding = Completer<void>();
      final StreamController<List<int>> dead = StreamController<List<int>>(
        onListen: holding.complete,
      );
      dead.add(utf8.encode('hel'));
      // 只把正文空闲这一个计时器调快。
      final Future<void> stalled = runZoned(
        () => expectLater(
          store.putChunk(
            target: target,
            body: dead.stream,
            rangeStart: 0,
            total: 5,
            declaredLength: 5,
          ),
          throwsA(
            isA<UploadRejected>().having(
              (UploadRejected e) => e.status,
              'status',
              408,
            ),
          ),
        ),
        zoneSpecification: ZoneSpecification(
          createTimer:
              (
                Zone self,
                ZoneDelegate parent,
                Zone zone,
                Duration d,
                void Function() f,
              ) => parent.createTimer(
                zone,
                d == UploadStore.bodyIdleTimeout
                    ? const Duration(milliseconds: 100)
                    : d,
                f,
              ),
        ),
      );
      await holding.future;
      final Future<({int received, bool complete})> retry = store.putChunk(
        target: target,
        body: bytes('lo'),
        rangeStart: 3,
        total: 5,
        declaredLength: 2,
      );
      await stalled;
      expect(await retry, (received: 5, complete: true));
      expect(File(target).readAsStringSync(), 'hello');
    });

    test('最后一步换不上目标：退回这一段，能重传', () async {
      final String target = UploadStore.resolveTarget(lib, 'ep.mkv');
      final File blocker = File(p.join(target, 'x'));
      await blocker.create(recursive: true);
      Future<({int received, bool complete})> last() => store.putChunk(
        target: target,
        body: bytes('lo'),
        rangeStart: 3,
        total: 5,
        declaredLength: 2,
      );
      await store.putChunk(
        target: target,
        body: bytes('hel'),
        rangeStart: 0,
        total: 5,
        declaredLength: 3,
      );
      await expectLater(last(), throwsA(isA<FileSystemException>()));
      expect(await store.received(target), 3);
      expect(await store.used(), 3);
      await Directory(target).delete(recursive: true);
      expect(await last(), (received: 5, complete: true));
      expect(File(target).readAsStringSync(), 'hello');
    });

    test('改名失败：旧文件原样还在（收尾不先删目标）', () async {
      final String target = UploadStore.resolveTarget(lib, 'ep.mkv');
      await File(target).create(recursive: true);
      await File(target).writeAsString('old');
      await IOOverrides.runZoned(
        () => expectLater(
          store.putChunk(
            target: target,
            body: bytes('hello'),
            rangeStart: 0,
            total: 5,
            declaredLength: 5,
          ),
          throwsA(isA<FileSystemException>()),
        ),
        createFile: (String path) =>
            _RenameFails(Zone.root.run(() => File(path))),
      );
      expect(File(target).readAsStringSync(), 'old');
      // Windows 的替换走原生改名，不经 File.rename。
    }, skip: Platform.isWindows);

    test('同时记账：一笔不少，账本文件不坏', () async {
      await Future.wait(<Future<void>>[
        for (int i = 1; i <= 20; i++) store.recordUsage(i),
      ]);
      expect(await store.used(), 210);
      expect(jsonDecode(await store.ledgerFile.readAsString()), <String, int>{
        'bytes': 210,
      });
    });
  });

  group('收满却没落地的 .part（BUG-6488）', () {
    late String target;
    late File part;

    setUp(() async {
      target = UploadStore.resolveTarget(lib, 'ep.mkv');
      part = File('$target.part');
      await part.create(recursive: true);
    });

    Future<({int received, bool complete})> put(
      String body, {
      required int start,
      int? total = 5,
    }) => store.putChunk(
      target: target,
      body: bytes(body),
      rangeStart: start,
      total: total,
      declaredLength: body.length,
    );
    final Matcher refused = throwsA(
      isA<UploadRejected>().having(
        (UploadRejected e) => e.status,
        'status',
        409,
      ),
    );

    test('收满就落地：不等流结束，多出来的字节不要', () async {
      for (final void Function(StreamController<List<int>>) tail
          in <void Function(StreamController<List<int>>)>[
            (StreamController<List<int>> c) {},
            (StreamController<List<int>> c) =>
                c.addError(const SocketException('client went away')),
            (StreamController<List<int>> c) => c.add(utf8.encode('more')),
          ]) {
        final StreamController<List<int>> body = StreamController<List<int>>();
        body
          ..add(utf8.encode('he'))
          ..add(utf8.encode('llo!'));
        tail(body);
        expect(
          await store
              .putChunk(
                target: target,
                body: body.stream,
                rangeStart: 0,
                total: 5,
                declaredLength: 0,
              )
              .timeout(const Duration(seconds: 5)),
          (received: 5, complete: true),
        );
        expect(File(target).readAsStringSync(), 'hello');
        expect(part.existsSync(), isFalse);
      }
    });

    test('状态不报「已收满」，补上最后一个字节就落地', () async {
      await part.writeAsString('hello');
      expect(await store.status(target), <String, Object?>{
        'received': 4,
        'partial': true,
      });
      expect(await put('o', start: 4), (received: 5, complete: true));
      expect(File(target).readAsStringSync(), 'hello');
      expect(await store.status(target), <String, Object?>{'received': 5});
    });

    test('一个字节的文件、不带正文的收尾请求也能落地', () async {
      await part.writeAsString('h');
      expect(await store.status(target), <String, Object?>{
        'received': 0,
        'partial': true,
      });
      expect(await put('h', start: 0, total: 1), (received: 1, complete: true));

      await part.writeAsString('hello');
      expect(await put('', start: 5), (received: 5, complete: true));
      expect(File(target).readAsStringSync(), 'hello');
    });

    test('内容不对时从头重传：收满的、比这个文件还长的 .part 都换掉', () async {
      for (final String stale in <String>['WRONG', 'WRONG and longer']) {
        await part.writeAsString(stale);
        expect(await put('hel', start: 0), (received: 3, complete: false));
        expect(await put('lo', start: 3), (received: 5, complete: true));
        expect(File(target).readAsStringSync(), 'hello', reason: stale);
      }
    });

    test('没收满的 .part 不受影响：从头传仍 409，不丢已收的', () async {
      await part.writeAsString('hel');
      await expectLater(put('hel', start: 0), refused);
      await expectLater(put('l', start: 1), refused);
      expect(part.readAsStringSync(), 'hel');
      // 比总长还长的 .part 不能接着它落地。
      await part.writeAsString('longer than five');
      await expectLater(put('', start: 16), refused);
      await expectLater(put('x', start: 15), refused);
      expect(File(target).existsSync(), isFalse);
    });
  });

  test('Content-Range 解析', () {
    expect(parseContentRange('bytes 0-99/1000'), (start: 0, total: 1000));
    expect(parseContentRange('bytes 500-999/*'), (start: 500, total: null));
    expect(parseContentRange('items 0-1/2'), isNull);
    expect(parseContentRange(null), isNull);
  });

  test('子目录建议：库根下两层内的目录，跳过隐藏目录与文件，/ 分隔、排序', () async {
    for (final String d in <String>['B', 'A/Season1/deep', '.cache/x']) {
      await Directory(p.join(lib.path, d)).create(recursive: true);
    }
    await File(p.join(lib.path, 'A', 'ep01.mkv')).writeAsString('x');
    expect(await UploadStore.subfolders(lib), <String>['A', 'A/Season1', 'B']);
  });

  test('子目录建议：库根不存在 → 空表，不抛', () async {
    expect(await UploadStore.subfolders(lib), isEmpty);
  });
}

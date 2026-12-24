import 'dart:convert';
import 'dart:io';

import 'package:fushi_server/src/admin/upload_store.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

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

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:path/path.dart' as p;

/// BUG-6481：云端 / WebDAV / SFTP 下载共用的落盘骨架，没下完的内容不出现在最终路径上。
void main() {
  test('writeSyncStreamToFile publishes only a complete download', () async {
    final Directory dir = Directory.systemTemp.createTempSync('sync_stream_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File dest = File(p.join(dir.path, 'library.db'));
    bool destSeenEarly = false;

    Stream<List<int>> body({required bool fail}) async* {
      yield <int>[1, 2, 3];
      destSeenEarly = destSeenEarly || dest.existsSync();
      if (fail) throw const SocketException('dropped');
      yield <int>[4];
    }

    await expectLater(
      writeSyncStreamToFile(source: body(fail: true), destination: dest),
      throwsA(isA<SocketException>()),
    );
    expect(dir.listSync(), isEmpty);

    await writeSyncStreamToFile(source: body(fail: false), destination: dest);
    expect(destSeenEarly, isFalse);
    expect(dest.readAsBytesSync(), <int>[1, 2, 3, 4]);

    await expectLater(
      writeSyncStreamToFile(source: body(fail: true), destination: dest),
      throwsA(isA<SocketException>()),
    );
    expect(dest.readAsBytesSync(), <int>[1, 2, 3, 4]);
    expect(dir.listSync(), hasLength(1));
  });
}

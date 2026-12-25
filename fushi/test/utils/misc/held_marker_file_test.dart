import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/held_marker_file.dart';

void main() {
  late Directory tmp;
  late File file;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_held_marker_');
    file = File('${tmp.path}/marker.txt');
  });
  tearDown(() async {
    await HeldMarkerFile.closeAllForTesting();
    tmp.deleteSync(recursive: true);
  });

  test('write 返回时内容已能被别的句柄读到；短内容盖长内容不露尾巴', () {
    final HeldMarkerFile marker = HeldMarkerFile(file)..write('长' * 3000);
    expect(file.readAsStringSync().trim(), '长' * 3000);
    marker.write('短');
    expect(file.readAsStringSync().trim(), '短');
  });

  test('接手上次运行留下的更长文件，旧内容整份盖掉', () {
    file.writeAsStringSync('旧' * 5000);
    HeldMarkerFile(file).write('新');
    expect(file.readAsStringSync().trim(), '新');
  });

  test('clear 抹成空白，consume 认作没有标记；没写过时 clear 不建文件', () {
    final HeldMarkerFile marker = HeldMarkerFile(file)..clear();
    expect(file.existsSync(), isFalse);
    marker
      ..write('x')
      ..clear();
    expect(HeldMarkerFile.consume(file), isNull);
  });

  test('consume 读出一次即清空，且不让仍开着的句柄写进脱链文件', () {
    final HeldMarkerFile marker = HeldMarkerFile(file)..write('第一条');
    expect(HeldMarkerFile.consume(file), '第一条');
    expect(HeldMarkerFile.consume(file), isNull);
    marker.write('第二条');
    expect(HeldMarkerFile.consume(file), '第二条');
  });

  test('prepare 在途时的写入：打开后落下最后一次的内容', () async {
    final HeldMarkerFile marker = HeldMarkerFile(file);
    final Future<void> ready = marker.prepare();
    marker
      ..write('先')
      ..write('后');
    await ready;
    expect(file.readAsStringSync().trim(), '后');
  });

  test('prepare 在途时写了又清：不留标记', () async {
    final HeldMarkerFile marker = HeldMarkerFile(file);
    final Future<void> ready = marker.prepare();
    marker
      ..write('词')
      ..clear();
    await ready;
    expect(HeldMarkerFile.consume(file), isNull);
  });
}

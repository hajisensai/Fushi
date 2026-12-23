import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/async_file_existence_cache.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  final LocalCoverPresence presence = LocalCoverPresence.instance;
  int notifications = 0;
  void onChange() => notifications++;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('local_cover_presence');
    notifications = 0;
    presence.addListener(onChange);
  });
  tearDown(() {
    presence.removeListener(onChange);
    dir.deleteSync(recursive: true);
  });

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 100));

  test('空路径没有图源', () {
    expect(presentCoverImage(null), isNull);
    expect(presentCoverImage(''), isNull);
  });

  test('文件在：首帧就给限尺寸图源，探到后不通知（不多重建一次）', () async {
    final File file = File(p.join(dir.path, 'a.png'))..writeAsBytesSync([1]);
    expect(presentCoverImage(file.path), isA<ResizeImage>());
    await settle();
    expect(notifications, 0);
    expect(presentCoverImage(file.path), isA<ResizeImage>());
  });

  test('文件不在：探到后通知并变 null；写入后 evict 触发重探、恢复', () async {
    final File file = File(p.join(dir.path, 'b.png'));
    expect(presentCoverImage(file.path), isNotNull);
    await settle();
    expect(notifications, 1);
    expect(presentCoverImage(file.path), isNull);

    file.writeAsBytesSync([1]);
    TestWidgetsFlutterBinding.ensureInitialized();
    evictLocalCoverCache(file.path);
    await settle();
    expect(notifications, 2);
    expect(presentCoverImage(file.path), isNotNull);
  });

  test('文件被删后 evict：已记为存在的也重探，变成无封面', () async {
    final File file = File(p.join(dir.path, 'c.png'))..writeAsBytesSync([1]);
    expect(presentCoverImage(file.path), isNotNull);
    await settle();

    file.deleteSync();
    TestWidgetsFlutterBinding.ensureInitialized();
    evictLocalCoverCache(file.path);
    await settle();
    expect(notifications, 1);
    expect(presentCoverImage(file.path), isNull);
  });

  test('「不在」过期后再问会重探：没有任何信号补上的文件也认得回来', () async {
    DateTime now = DateTime(2026);
    int changed = 0;
    final AsyncFileExistenceCache cache = AsyncFileExistenceCache(
      onChanged: () => changed++,
      unknownDrawnAs: true,
      missingValidFor: const Duration(seconds: 5),
      now: () => now,
    );
    final File file = File(p.join(dir.path, 'd.png'));
    cache.lookup(file.path);
    await settle();
    expect(changed, 1);

    file.writeAsBytesSync([1]);
    expect(cache.lookup(file.path), isFalse);
    await settle();
    expect(cache.lookup(file.path), isFalse, reason: '有效期内不重探');

    now = now.add(const Duration(seconds: 5));
    expect(cache.lookup(file.path), isFalse, reason: '旧答案用到新答案回来');
    await settle();
    expect(changed, 2);
    expect(cache.lookup(file.path), isTrue);
  });
}

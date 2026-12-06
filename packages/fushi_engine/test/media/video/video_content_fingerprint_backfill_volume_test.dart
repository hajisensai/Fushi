// 内容指纹回填（backfillVideoContentFingerprints）对「文件直接放在挂载容器下一层」的行：
// `/media/<卷标>/x.mkv` 的卷根是 `/media/<卷标>`（文件所在目录），卷在线就要算指纹。
//
// PR #4759 复审 nit：卷根取到文件自身时，「卷在不在线」变成「文件是不是目录」，回填与
// 整文件哈希升级会永久跳过这些行。`video_storage_presence_test` 只钉 videoStorageVolumeRoot
// 的返回值，这里在回填这一层钉：真走 backfill → videoStorageVolumeRoot →
// videoStorageVolumeOnline → File.stat。`/media/...` 在测试机上建不出来，用 dart:io 的
// [IOOverrides] 把这一个卷根与文件映射到临时目录里的真目录 / 真文件（其余路径原样走真
// 文件系统），不改生产代码、不加注入口。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _volume = '/media/FUSHI-USB';
const String _onVolume = '$_volume/ep01.mkv';
const String _offlineVolumeFile = '/media/FUSHI-GONE/ep02.mkv';

void main() {
  late Directory temp;
  late File realFile;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi-backfill-volume-');
    realFile = File(p.join(temp.path, 'ep01.mkv'))
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  test('卷根下直接放文件：卷在线就回填指纹；卷不在线的行整卷跳过', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    for (final (String uid, String path) in <(String, String)>[
      ('video/01', _onVolume),
      ('video/02', _offlineVolumeFile),
    ]) {
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(uid),
          title: Value<String>(uid),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
        ),
      );
    }

    final List<String> hashed = <String>[];
    // 覆写之外的路径原样走真文件系统：在外层 zone 里构造，覆写不会递归到自己。
    final Zone outer = Zone.current;
    final int written = await IOOverrides.runZoned(
      () => backfillVideoContentFingerprints(
        db,
        fingerprintOf: (String path) async {
          hashed.add(path);
          return const VideoContentFingerprint(
            sizeBytes: 4,
            modifiedAtMs: 1,
            value: 'sha256:00',
          );
        },
      ),
      createDirectory: (String path) =>
          outer.run(() => Directory(path == _volume ? temp.path : path)),
      stat: (String path) => outer.run(
        () => FileStat.stat(path == _onVolume ? realFile.path : path),
      ),
    );

    expect(hashed, <String>[
      _onVolume,
    ], reason: '卷根若取到文件自身（$_onVolume），「卷在线」判成「文件是目录」，这一行永远补不上');
    expect(written, 1);
    final Map<String, VideoContentFingerprintRow> rows = await db
        .allVideoContentFingerprints();
    expect(rows.keys, <String>['video/01']);
    expect(rows['video/01']!.fingerprint, 'sha256:00');
  });
}

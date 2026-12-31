import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_source_fingerprint.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 反馈 LzfL3Q7xk1：本机视频制卡要把整部视频读完算指纹，算过的只记在进程内存里——
/// 重开 app 后第一张卡又从头读一遍，库里后台算好的整文件哈希没人用。
void main() {
  const String uid = 'video/01';
  final String hash = 'ab' * 32;
  late Directory temp;
  late File video;
  late FushiDatabase db;
  late int reads;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('library-video-hash-');
    video = File(p.join(temp.path, 'ep01.mkv'))
      ..writeAsBytesSync(List<int>.filled(200 * 1024, 7));
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    reads = 0;
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>(uid),
        title: const Value<String>('ep01'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(video.path)),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  /// 每次给一个新的 [VideoSourceFingerprint]：等于重开了一次 app（没有内存缓存）。
  Future<String> afterRestart() => libraryVideoFullHash(
    db,
    bookUid: uid,
    path: video.path,
    fingerprints: VideoSourceFingerprint(
      compute: (String _, FileStat _, VideoFingerprintCancellation _) async {
        reads++;
        return hash;
      },
    ),
  );

  Future<void> record(String value, {int? modifiedAtMs}) async {
    final FileStat stat = await video.stat();
    await recordVideoContentFingerprint(
      db,
      uid,
      VideoContentFingerprint(
        sizeBytes: stat.size,
        modifiedAtMs: modifiedAtMs ?? stat.modified.millisecondsSinceEpoch,
        value: value,
      ),
    );
  }

  Future<String?> stored() async =>
      (await db.allVideoContentFingerprints())[uid]?.fingerprint;

  test('库里已有整文件哈希 → 不读视频', () async {
    await record('sha256:$hash');
    expect(await afterRestart(), hash);
    expect(reads, 0);
  });

  test('库里只有采样指纹 → 读一遍并记回库里，重开后不再读', () async {
    await record('osh:0123456789abcdef');
    expect(await afterRestart(), hash);
    expect(await stored(), 'sha256:$hash');
    expect(await afterRestart(), hash);
    expect(reads, 1);
  });

  test('文件在记下之后换过 → 不用旧哈希，也不拿新哈希盖旧行', () async {
    final String stale = 'sha256:${'cd' * 32}';
    await record(stale, modifiedAtMs: 1);
    expect(await afterRestart(), hash);
    expect(reads, 1);
    expect(await stored(), stale);
  });
}

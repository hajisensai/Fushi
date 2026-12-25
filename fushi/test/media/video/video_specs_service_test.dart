import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_dynamic_range.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';

import '../../helpers/real_until.dart';

/// 规格服务：缓存三层（内存 → DB → ffprobe）、失效判据、并发上限。
///
/// 探测入口是注入的，不真起 ffprobe；但**文件是真的**（写进临时目录），因为失效判据
/// 依赖真实的 `FileStat.size` / `modified`，拿假 stat 测等于没测。
void main() {
  late Directory tempDir;
  late FushiDatabase db;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('fushi_specs_service');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  String writeFile(String name, {int size = 1024}) {
    final File file = File('${tempDir.path}${Platform.pathSeparator}$name');
    file.writeAsBytesSync(List<int>.filled(size, 0));
    return file.path;
  }

  VideoProbeFacts facts({
    int width = 3840,
    int height = 2160,
    String transfer = 'smpte2084',
    List<AudioTrackFacts> audio = const <AudioTrackFacts>[],
  }) => VideoProbeFacts(
    durationMs: 90 * 60 * 1000,
    containerBitrate: 15000000,
    video: VideoStreamFacts(
      codec: 'hevc',
      width: width,
      height: height,
      pixelFormat: 'yuv420p10le',
      bitDepth: 10,
      frameRateMilli: 23976,
      colorPrimaries: 'bt2020',
      colorTransfer: transfer,
    ),
    audioTracks: audio,
  );

  test('探一次后可同步读到，且落库', () async {
    final String path = writeFile('a.mkv');
    int probeCalls = 0;
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async {
        probeCalls++;
        return facts();
      },
    );
    addTearDown(service.dispose);

    expect(service.specsFor(path), isNull, reason: '探之前同步读必须是 null');

    final VideoProbeFacts? resolved = await service.resolve(path);
    expect(resolved, isNotNull);
    expect(probeCalls, 1);

    // 同步读now命中
    final VideoProbeFacts? cached = service.specsFor(path);
    expect(cached!.video!.resolutionLabel, '4K');
    expect(cached.video!.dynamicRange, VideoDynamicRange.hdr10);

    // 真落库了
    final VideoFileSpecRow? row = await db.videoFileSpec(
      rootRegistry.toStored(path),
    );
    expect(row, isNotNull);
    expect(row!.width, 3840);
    expect(row.colorTransfer, 'smpte2084');
    expect(row.probeVersion, kVideoProbeFieldSetVersion);
    expect(row.fileSizeBytes, 1024, reason: '失效判据要存真实文件大小');
  });

  test('第二个服务实例从 DB 命中，不再探', () async {
    final String path = writeFile('b.mkv');
    final VideoSpecsService first = VideoSpecsService(
      db,
      probe: (String p) async => facts(),
    );
    await first.resolve(path);
    first.dispose();

    int secondProbeCalls = 0;
    final VideoSpecsService second = VideoSpecsService(
      db,
      probe: (String p) async {
        secondProbeCalls++;
        return facts();
      },
    );
    addTearDown(second.dispose);

    await second.prime(<String>[path]);
    expect(secondProbeCalls, 0, reason: 'DB 命中就不该再起 ffprobe');
    expect(second.specsFor(path)!.video!.resolutionLabel, '4K');
  });

  group('失效判据', () {
    test('文件大小变了 → 重探', () async {
      final String path = writeFile('c.mkv', size: 100);
      final VideoSpecsService first = VideoSpecsService(
        db,
        probe: (String p) async => facts(),
      );
      await first.resolve(path);
      first.dispose();

      // 换了个更大的同名文件（换片源）。
      File(path).writeAsBytesSync(List<int>.filled(5000, 1));

      int probeCalls = 0;
      final VideoSpecsService second = VideoSpecsService(
        db,
        probe: (String p) async {
          probeCalls++;
          return facts(width: 1920, height: 1080, transfer: 'bt709');
        },
      );
      addTearDown(second.dispose);

      final VideoProbeFacts? fresh = await second.resolve(path);
      expect(probeCalls, 1, reason: '大小变了必须重探');
      expect(fresh!.video!.resolutionLabel, '1080p');
      expect(fresh.video!.dynamicRange, VideoDynamicRange.sdr);
    });

    test('探测器字段集版本变了 → 重探', () async {
      final String path = writeFile('d.mkv');
      final FileStat stat = File(path).statSync();
      // 直接塞一条「上个版本探的」缓存行。
      await db.upsertVideoFileSpec(
        videoFileSpecCompanion(
          filePath: path,
          facts: facts(),
          fileSizeBytes: stat.size,
          fileModifiedAt: stat.modified.millisecondsSinceEpoch,
        ).copyWith(probeVersion: const Value<int>(0)),
      );

      int probeCalls = 0;
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String p) async {
          probeCalls++;
          return facts();
        },
      );
      addTearDown(service.dispose);

      await service.prime(<String>[path]);
      await service.drain();
      expect(probeCalls, 1, reason: '字段集扩了，旧行的新字段是空的，必须重探');
    });

    test('文件不存在 → 不探，也不下「没有规格」的结论（BUG-6847）', () async {
      final String missing = '${tempDir.path}${Platform.pathSeparator}nope.mkv';
      int probeCalls = 0;
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String p) async {
          probeCalls++;
          return facts();
        },
      );
      addTearDown(service.dispose);

      expect(await service.resolve(missing), isNull);
      expect(probeCalls, 0, reason: '文件都没有，起 ffprobe 是白起');
      expect(service.isResolved(missing), isFalse, reason: '读不到不等于没有规格');
      await service.prime(<String>[missing]);
      await service.drain();
      expect(probeCalls, 0);
    });
  });

  test('探不出规格时不落库（否则永远命中空壳、再也不重试）', () async {
    final String path = writeFile('e.mkv');
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async => VideoProbeFacts.empty,
    );
    addTearDown(service.dispose);

    expect(await service.resolve(path), isNull);
    expect(
      await db.videoFileSpec(rootRegistry.toStored(path)),
      isNull,
      reason: '空结果不该在库里留一行',
    );
    expect(service.isResolved(path), isTrue, reason: '本次会话内不重试');
  });

  test('prime 批量：已知的跳过，只探缺的', () async {
    final String known = writeFile('f1.mkv');
    final String unknown = writeFile('f2.mkv');

    final VideoSpecsService seeder = VideoSpecsService(
      db,
      probe: (String p) async => facts(),
    );
    await seeder.resolve(known);
    seeder.dispose();

    final List<String> probed = <String>[];
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async {
        probed.add(p);
        return facts();
      },
    );
    addTearDown(service.dispose);

    await service.prime(<String>[known, unknown]);
    await service.drain();

    expect(probed, <String>[unknown], reason: '只该探库里没有的那个');
    expect(service.specsFor(known), isNotNull);
    expect(service.specsFor(unknown), isNotNull);
  });

  test('并发不超过上限', () async {
    final List<String> paths = <String>[
      for (int i = 0; i < 8; i++) writeFile('g$i.mkv'),
    ];
    int running = 0;
    int peak = 0;
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async {
        running++;
        peak = peak > running ? peak : running;
        // 让出事件循环，制造真正的重叠窗口。
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        running--;
        return facts();
      },
    );
    addTearDown(service.dispose);

    await service.prime(paths);
    await service.drain();

    expect(
      peak,
      lessThanOrEqualTo(kVideoSpecsProbeConcurrency),
      reason: '并发上限被突破会跟正在播放的视频抢磁盘',
    );
    expect(peak, greaterThan(1), reason: '也不能退化成串行');
    for (final String path in paths) {
      expect(service.specsFor(path), isNotNull, reason: '$path 应已探完');
    }
  });

  test('音轨往返落库不丢字段', () async {
    final String path = writeFile('h.mkv');
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async => facts(
        audio: const <AudioTrackFacts>[
          AudioTrackFacts(
            index: 1,
            codec: 'flac',
            channels: 6,
            channelLayout: '5.1',
            sampleRate: 48000,
            language: 'jpn',
            title: '日本語 5.1',
            isDefault: true,
          ),
          AudioTrackFacts(
            index: 2,
            codec: 'aac',
            channels: 2,
            channelLayout: 'stereo',
            language: 'eng',
            isCommentary: true,
          ),
        ],
      ),
    );
    addTearDown(service.dispose);

    await service.resolve(path);

    // 换一个实例，强制走「从 DB 解码」这条路。
    final VideoSpecsService reader = VideoSpecsService(
      db,
      probe: (String p) async => VideoProbeFacts.empty,
    );
    addTearDown(reader.dispose);
    await reader.prime(<String>[path]);

    final List<AudioTrackFacts> tracks = reader.specsFor(path)!.audioTracks;
    expect(tracks, hasLength(2));
    expect(tracks[0].codecLabel, 'FLAC');
    expect(tracks[0].channelLabel, '5.1');
    expect(tracks[0].language, 'jpn');
    expect(tracks[0].title, '日本語 5.1');
    expect(tracks[0].isDefault, isTrue);
    expect(tracks[1].isCommentary, isTrue);
    expect(tracks[1].channelLabel, '2.0');
  });

  test('落库失败不丢已探到的结果（探测成功 ≠ 持久化成功）', () async {
    final String path = writeFile('j.mkv');
    // 制造一个必然写失败的持久化层。**不能用 db.close()**：实测 drift 关闭后的
    // 查询既不抛也不挂，读返回 null、写返回 0，根本造不出失败。把表 drop 掉才是
    // 真的会抛（no such table）。
    await db.customStatement('DROP TABLE video_file_specs');

    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async => facts(),
    );
    addTearDown(service.dispose);

    final VideoProbeFacts? resolved = await service.resolve(path);
    expect(resolved, isNotNull, reason: 'ffprobe 明明成功了');
    expect(
      service.specsFor(path),
      isNotNull,
      reason:
          '写库失败只是丢了跨启动缓存，本次会话的事实照样有效——'
          '一起判死会让角标在探测成功时消失，且 isResolved 已 true 不再重试',
    );
    expect(service.specsFor(path)!.video!.resolutionLabel, '4K');
  });

  test('resolve 与队列共用在途表：同一文件不会并发探两次', () async {
    final String path = writeFile('k.mkv');
    int probeCalls = 0;
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async {
        probeCalls++;
        // 留出重叠窗口：prime 起的那次还没落地，resolve 就进来了。
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        return facts();
      },
    );
    addTearDown(service.dispose);

    // 集卡渲染排队 + 用户紧接着开「媒体信息」弹窗。
    final Future<void> primed = service.prime(<String>[path]);
    final Future<VideoProbeFacts?> resolved = service.resolve(path);
    await primed;
    final VideoProbeFacts? facts0 = await resolved;
    await service.drain();

    expect(probeCalls, 1, reason: '起第二个 ffprobe 正好废掉并发上限想守的东西（别跟播放中的视频抢 IO）');
    expect(facts0, isNotNull);
    expect(service.specsFor(path), isNotNull);
  });

  test('invalidate 清掉内存与库两处', () async {
    final String path = writeFile('i.mkv');
    final VideoSpecsService service = VideoSpecsService(
      db,
      probe: (String p) async => facts(),
    );
    addTearDown(service.dispose);

    await service.resolve(path);
    expect(await db.videoFileSpec(rootRegistry.toStored(path)), isNotNull);

    await service.invalidate(path);
    expect(service.specsFor(path), isNull);
    expect(service.isResolved(path), isFalse);
    expect(await db.videoFileSpec(rootRegistry.toStored(path)), isNull);
  });

  group('删书时回收规格缓存（表以文件路径为键、与 book 无 FK，没人清就只增不减）', () {
    // 第 3 批起路径列存逻辑路径（StoredPath），行经类型化 companion 写入，与生产写入同一编码。
    Future<void> insertBook(
      String bookUid,
      String videoPath, {
      List<String>? episodes,
    }) => db
        .into(db.videoBooks)
        .insert(
          VideoBooksCompanion.insert(
            bookUid: bookUid,
            title: bookUid,
            videoPath: rootRegistry.toStored(videoPath),
            importedAt: const Value<int?>(1700000000),
            playlistJson: episodes == null
                ? const Value<List<StoredPlaylistEntry>?>.absent()
                : Value<List<StoredPlaylistEntry>?>(<StoredPlaylistEntry>[
                    for (int i = 0; i < episodes.length; i++)
                      StoredPlaylistEntry(
                        title: '${i + 1}',
                        path: rootRegistry.toStored(episodes[i]),
                      ),
                  ]),
          ),
        );

    test('单视频：删书清掉它的规格行', () async {
      const String main = r'D:\media\solo.mkv';
      await insertBook('solo', main);
      await db.upsertVideoFileSpec(
        videoFileSpecCompanion(
          filePath: main,
          facts: facts(),
          fileSizeBytes: 1,
          fileModifiedAt: 1,
        ),
      );
      expect(await db.videoFileSpec(rootRegistry.toStored(main)), isNotNull);

      await db.deleteVideoBook('solo');
      expect(await db.videoFileSpec(rootRegistry.toStored(main)), isNull);
    });

    test('播放列表：每一集的规格行都要清', () async {
      const String main = r'D:\media\ep1.mkv';
      const String ep2 = r'D:\media\ep2.mkv';
      const String ep3 = r'D:\media\ep3.mkv';
      await insertBook('series', main, episodes: <String>[main, ep2, ep3]);
      for (final String path in <String>[main, ep2, ep3]) {
        await db.upsertVideoFileSpec(
          videoFileSpecCompanion(
            filePath: path,
            facts: facts(),
            fileSizeBytes: 1,
            fileModifiedAt: 1,
          ),
        );
      }

      await db.deleteVideoBook('series');

      for (final String path in <String>[main, ep2, ep3]) {
        expect(
          await db.videoFileSpec(rootRegistry.toStored(path)),
          isNull,
          reason: '$path 该被清',
        );
      }
    });

    test('别的书的规格行不受牵连', () async {
      const String mine = r'D:\media\mine.mkv';
      const String other = r'D:\media\other.mkv';
      await insertBook('mine', mine);
      for (final String path in <String>[mine, other]) {
        await db.upsertVideoFileSpec(
          videoFileSpecCompanion(
            filePath: path,
            facts: facts(),
            fileSizeBytes: 1,
            fileModifiedAt: 1,
          ),
        );
      }

      await db.deleteVideoBook('mine');

      expect(await db.videoFileSpec(rootRegistry.toStored(mine)), isNull);
      expect(
        await db.videoFileSpec(rootRegistry.toStored(other)),
        isNotNull,
        reason: '只清这本书涉及的文件',
      );
    });

    test('坏 playlist_json 不让删除事务回滚（只清主视频）', () async {
      const String main = r'D:\media\broken.mkv';
      await insertBook('broken', main);
      // 播放列表列直接写坏文本（模拟脏库），绕过类型化编码。
      await db.customStatement(
        'UPDATE video_books SET playlist_json = ? WHERE book_uid = ?',
        <Object?>['{not json at all', 'broken'],
      );
      await db.upsertVideoFileSpec(
        videoFileSpecCompanion(
          filePath: main,
          facts: facts(),
          fileSizeBytes: 1,
          fileModifiedAt: 1,
        ),
      );

      await db.deleteVideoBook('broken');

      expect(await db.videoFileSpec(rootRegistry.toStored(main)), isNull);
      expect(
        await (db.select(
          db.videoBookEntries,
        )..where((t) => t.bookUid.equals('broken'))).getSingleOrNull(),
        isNull,
        reason: '书本身必须删掉——不能因为一条脏缓存键让整个事务回滚',
      );
    });
  });

  group('BUG-2571 「这次没探成」不是「这文件没规格」', () {
    test('探测不可用不写负缓存：isResolved 保持 false，显式 resolve 会重探到结果', () async {
      final String path = writeFile('unavail.mkv');
      int probeCalls = 0;
      final VideoSpecsService service = VideoSpecsService(
        db,
        // 第一次「没探成」（超时 / 没有 ffprobe），之后恢复正常。
        probe: (String p) async {
          probeCalls++;
          return probeCalls == 1 ? VideoProbeFacts.unavailable : facts();
        },
      );
      addTearDown(service.dispose);

      await service.prime(<String>[path]);
      await service.drain();

      expect(probeCalls, 1);
      expect(
        service.isResolved(path),
        isFalse,
        reason:
            '没得出结论就不是结论——修复前这里会被记成 null 并永久 true，'
            '本次会话再也不重探，角标永远空着',
      );
      expect(service.specsFor(path), isNull);

      // 用户点开详情页 = 显式要结果，绕过冷却立刻重探。
      final VideoProbeFacts? again = await service.resolve(path);
      expect(probeCalls, 2, reason: '可重试的失败必须能重试');
      expect(again, isNotNull);
      expect(service.specsFor(path)!.video!.resolutionLabel, '4K');
      expect(service.isResolved(path), isTrue);
    });

    test('冷却期内 prime 不重排：不可用不会变成探测风暴', () async {
      final String path = writeFile('cooldown.mkv');
      int probeCalls = 0;
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String p) async {
          probeCalls++;
          return VideoProbeFacts.unavailable;
        },
      );
      addTearDown(service.dispose);

      for (int i = 0; i < 5; i++) {
        await service.prime(<String>[path]);
        await service.drain();
      }

      expect(probeCalls, 1, reason: '滚动反复 prime 同一屏时，不能每次都再烧一次必然失败的探测');
    });

    test('对照组：探完了确实没东西（empty）仍是终局结论，不再重探', () async {
      final String path = writeFile('nothing.mkv');
      int probeCalls = 0;
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String p) async {
          probeCalls++;
          return VideoProbeFacts.empty;
        },
      );
      addTearDown(service.dispose);

      await service.prime(<String>[path]);
      await service.drain();
      expect(service.isResolved(path), isTrue, reason: 'empty 是结论');
      expect(service.specsFor(path), isNull);

      await service.resolve(path);
      expect(probeCalls, 1, reason: '终局结论不该被重探');
    });

    test('文件被替换时连冷却一起作废', () async {
      final String path = writeFile('replaced.mkv');
      int probeCalls = 0;
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String p) async {
          probeCalls++;
          return probeCalls == 1 ? VideoProbeFacts.unavailable : facts();
        },
      );
      addTearDown(service.dispose);

      await service.prime(<String>[path]);
      await service.drain();
      expect(probeCalls, 1);

      await service.invalidate(path);
      await service.prime(<String>[path]);
      await service.drain();

      expect(probeCalls, 2, reason: '换了文件就该立刻能重探，不等冷却');
      expect(service.specsFor(path), isNotNull);
    });
  });

  group('BUG-6835 成批需求（openDemand）', () {
    late DateTime clock;
    late List<String> probed;
    late Map<String, VideoProbeFacts> answers;
    late VideoSpecsService service;

    setUp(() {
      clock = DateTime(2026, 12, 25);
      probed = <String>[];
      answers = <String, VideoProbeFacts>{};
      service = VideoSpecsService(
        db,
        probe: (String path) async {
          probed.add(path);
          return answers[path] ?? facts();
        },
        now: () => clock,
      );
    });

    tearDown(() => service.dispose());

    void passCooldown() => clock = clock.add(
      kVideoSpecsProbeRetryCooldown + const Duration(seconds: 1),
    );

    test('不受视口队列容量限制；重复交不重复探', () async {
      final List<String> paths = <String>[
        for (int i = 0; i < kVideoSpecsQueueCapacity + 20; i++)
          writeFile('v$i.mkv', size: 1),
      ];
      final VideoSpecsDemand demand = service.openDemand();
      final Future<void> first = demand.want(paths);
      expect(paths.every(demand.contains), isTrue, reason: '查库期间也算交过');
      await demand.want(paths);
      await first;
      await service.drain();

      expect(probed, hasLength(paths.length));
      expect(probed.toSet(), paths.toSet());
      expect(paths.every(service.isResolved), isTrue);
      expect(paths.any(demand.contains), isFalse, reason: '有结论就不再占着');
    });

    test('库里已有的不探', () async {
      final String path = writeFile('stored.mkv');
      await service.resolve(path);
      final VideoSpecsService next = VideoSpecsService(
        db,
        probe: (String _) async => fail('命中库行就不该探'),
      );
      addTearDown(next.dispose);
      await next.openDemand().want(<String>[path]);
      expect(next.isResolved(path), isTrue);
    });

    test('视口优先：后来的 prime 先于还没轮到的成批需求', () async {
      final List<String> bulk = <String>[
        for (int i = 0; i < 6; i++) writeFile('bulk$i.mkv'),
      ];
      final String visible = writeFile('visible.mkv');
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(bulk);
      await service.prime(<String>[visible]);
      await service.drain();
      expect(probed.indexOf(visible), lessThan(probed.indexOf(bulk.last)));
      expect(probed, hasLength(7));
    });

    test('视口的同一路径被撤下队列：成批需求照样补上', () async {
      final List<String> blockers = <String>[
        writeFile('b0.mkv'),
        writeFile('b1.mkv'),
      ];
      final String path = writeFile('shared.mkv');
      service.retain(path);
      await service.prime(blockers);
      await service.prime(<String>[path]);
      final VideoSpecsDemand demand = service.openDemand();
      final Future<void> want = demand.want(<String>[path]);
      service.release(path);
      await want;
      await service.drain();
      expect(service.isResolved(path), isTrue);
      expect(probed.where((String p) => p == path), hasLength(1));
    });

    test('后端一直不可用：每条只探一轮就停，过了冷却也不自己再起', () async {
      final List<String> paths = <String>[
        for (int i = 0; i < 5; i++) writeFile('u$i.mkv'),
      ];
      for (final String path in paths) {
        answers[path] = VideoProbeFacts.unavailable;
      }
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(paths);
      await service.drain();
      expect(probed, hasLength(5));

      passCooldown();
      await demand.want(paths);
      await service.drain();
      expect(probed, hasLength(5), reason: '没有新事件，重复交不算');

      demand.retry();
      await service.drain();
      expect(probed, hasLength(10), reason: '用户明示再试：每条再探一轮，仍只一轮');
      expect(paths.every(demand.contains), isTrue, reason: '仍欠着结论');
    });

    test('没探成的：冷却过后别的文件探出结论，自动补探', () async {
      final String path = writeFile('late.mkv');
      answers[path] = VideoProbeFacts.unavailable;
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(<String>[path]);
      await service.drain();
      answers.remove(path);

      await service.resolve(writeFile('other1.mkv'));
      await service.drain();
      expect(service.isResolved(path), isFalse, reason: '冷却没过不补');

      passCooldown();
      await service.resolve(writeFile('other2.mkv'));
      await service.drain();
      expect(service.isResolved(path), isTrue);
      expect(probed.where((String p) => p == path), hasLength(2));
    });

    test('没探成的：冷却过后用户明示再试就补探', () async {
      final String path = writeFile('again.mkv');
      answers[path] = VideoProbeFacts.unavailable;
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(<String>[path]);
      await service.drain();
      answers.remove(path);

      passCooldown();
      demand.retry();
      await service.drain();
      expect(service.isResolved(path), isTrue);
    });

    test('确实没有规格的是终局结论：怎么催都不再探', () async {
      final String empty = writeFile('empty.mkv');
      answers[empty] = VideoProbeFacts.empty;
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(<String>[empty]);
      await service.drain();
      expect(probed, <String>[empty]);

      passCooldown();
      demand.retry();
      await demand.want(<String>[empty]);
      await service.resolve(writeFile('other.mkv'));
      await service.drain();
      expect(probed.where((String p) => p == empty), hasLength(1));
      expect(service.isResolved(empty), isTrue);
    });

    test('关掉需求：还没轮到的撤掉，关后的调用都是空操作', () async {
      final List<String> paths = <String>[
        for (int i = 0; i < 10; i++) writeFile('c$i.mkv'),
      ];
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(paths);
      demand.close();
      await service.drain();
      expect(probed.length, lessThanOrEqualTo(kVideoSpecsProbeConcurrency));

      final int before = probed.length;
      await demand.want(paths);
      demand.retry();
      await service.drain();
      expect(probed, hasLength(before));
    });
  });

  group('BUG-6835 复审：没有死角', () {
    late List<String> probed;
    late Map<String, VideoProbeFacts> answers;
    late VideoSpecsService service;

    setUp(() {
      probed = <String>[];
      answers = <String, VideoProbeFacts>{};
      service = VideoSpecsService(
        db,
        probe: (String path) async {
          probed.add(path);
          return answers[path] ?? facts();
        },
      );
    });

    tearDown(() => service.dispose());

    Future<void> seedBook(String uid, String path) => db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: uid,
        videoPath: rootRegistry.toStored(path),
      ),
    );

    test('冷却期内关掉再开：新需求照样全部探到', () async {
      final List<String> paths = <String>[
        for (int i = 0; i < 5; i++) writeFile('r$i.mkv'),
      ];
      for (final String path in paths) {
        answers[path] = VideoProbeFacts.unavailable;
      }
      final VideoSpecsDemand first = service.openDemand();
      await first.want(paths);
      await service.drain();
      first.close();
      answers.clear();

      await service.openDemand().want(paths);
      await service.drain();
      expect(paths.where(service.isResolved), hasLength(5));
    });

    test('冷却期内用户明示再试：立刻重探', () async {
      final String path = writeFile('now.mkv');
      answers[path] = VideoProbeFacts.unavailable;
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(<String>[path]);
      await service.drain();
      answers.clear();

      demand.retry();
      await service.drain();
      expect(service.isResolved(path), isTrue);
    });

    test('BUG-6847 读不到的文件不是「没有规格」：回来后再试就有', () async {
      final String path = writeFile('away.mkv');
      File(path).renameSync('$path.away');
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(<String>[path]);
      await service.drain();
      expect(probed, isEmpty, reason: '文件都没有，起 ffprobe 是白起');
      expect(service.isResolved(path), isFalse);

      File('$path.away').renameSync(path);
      demand.retry();
      await service.drain();
      expect(service.specsFor(path)?.video?.resolutionLabel, '4K');
    });

    test('BUG-6847 库里已有规格的文件，离开又回来：用库里的，不重探', () async {
      final String path = writeFile('known.mkv');
      await service.resolve(path);
      File(path).renameSync('$path.away');
      final List<String> again = <String>[];
      final VideoSpecsService next = VideoSpecsService(
        db,
        probe: (String p) async {
          again.add(p);
          return VideoProbeFacts.empty;
        },
      );
      addTearDown(next.dispose);
      final VideoSpecsDemand demand = next.openDemand();
      await demand.want(<String>[path]);
      await next.drain();
      File('$path.away').renameSync(path);
      demand.retry();
      await next.drain();
      expect(next.specsFor(path)?.video?.resolutionLabel, '4K');
      expect(again, isEmpty);
    });

    group('BUG-6847 整块存储离线', () {
      late bool online;
      late int asked;
      late DateTime clock;
      late VideoSpecsService nas;

      /// 服务此刻设着的唤醒（撤掉的、响过的不算）。
      late List<_FakeTimer> timers;
      List<_FakeTimer> armed() =>
          timers.where((_FakeTimer t) => t.isActive).toList();

      /// 时间走到下一次唤醒并让它响，返回等了多久。
      Future<Duration> ring() async {
        final _FakeTimer timer = armed().single;
        clock = clock.add(timer.duration);
        timer.fire();
        await nas.drain();
        return timer.duration;
      }

      setUp(() {
        timers = <_FakeTimer>[];
        online = false;
        asked = 0;
        clock = DateTime(2026, 12, 25);
        nas = VideoSpecsService(
          db,
          probe: (String path) async {
            probed.add(path);
            return facts();
          },
          now: () => clock,
          volumeOnline: (String _) async {
            asked++;
            return online;
          },
          startTimer: (Duration duration, void Function() onFire) {
            final _FakeTimer timer = _FakeTimer(duration, onFire);
            timers.add(timer);
            return timer;
          },
        );
      });

      tearDown(() => nas.dispose());

      void away(String path) => File(path).renameSync('$path.away');
      void back(String path) => File('$path.away').renameSync(path);

      test('只问一次在不在；接回来后有一个文件读到，其余全部自动补上', () async {
        final List<String> paths = <String>[
          for (int i = 0; i < 40; i++) writeFile('n$i.mkv'),
        ];
        paths.forEach(away);
        final VideoSpecsDemand demand = nas.openDemand();
        await demand.want(paths);
        await nas.drain();
        expect(probed, isEmpty);
        expect(paths.where(nas.isResolved), isEmpty);
        expect(asked, lessThanOrEqualTo(kVideoSpecsProbeConcurrency));

        paths.forEach(back);
        online = true;
        await nas.resolve(writeFile('other.mkv'));
        await nas.drain();
        expect(paths.every(nas.isResolved), isTrue);
      });

      List<String> offline(int count) {
        final List<String> paths = <String>[
          for (int i = 0; i < count; i++) writeFile('w$i.mkv'),
        ];
        paths.forEach(away);
        return paths;
      }

      test('断开后没有别的文件可探：冷却到期只放一个去试，读到就自动补完', () async {
        final List<String> paths = offline(30);
        await nas.openDemand().want(paths);
        await nas.drain();
        expect(paths.where(nas.isResolved), isEmpty);

        paths.forEach(back);
        online = true;
        expect(armed(), hasLength(1), reason: '一次性的唤醒，不是周期轮询');
        expect(await ring(), kVideoSpecsProbeRetryCooldown);
        expect(paths.every(nas.isResolved), isTrue);
        expect(armed(), isEmpty, reason: '没有欠着的就不再设');
      });

      test('试的那个文件已经被删：存储在线就放开其余的', () async {
        final List<String> paths = offline(5);
        await nas.openDemand().want(paths);
        await nas.drain();
        paths.skip(1).forEach(back);
        online = true;
        await ring();
        expect(paths.skip(1).every(nas.isResolved), isTrue);
        expect(nas.isResolved(paths.first), isFalse);
        expect(armed(), isEmpty);
      });

      test('一直离线：每次只问一个文件，间隔逐次翻倍', () async {
        final List<String> paths = offline(20);
        await nas.openDemand().want(paths);
        await nas.drain();
        final int first = asked;
        final List<Duration> waits = <Duration>[
          for (int i = 0; i < 4; i++) await ring(),
        ];
        expect(waits, <Duration>[
          for (final int times in <int>[1, 2, 4, 8])
            kVideoSpecsProbeRetryCooldown * times,
        ]);
        expect(asked - first, 4, reason: '每次唤醒只问一次在不在');
        expect(probed, isEmpty);
      });

      test('暂停 / 关掉 / 销毁：唤醒立即撤掉', () async {
        final List<String> paths = offline(3);
        final VideoSpecsDemand demand = nas.openDemand();
        await demand.want(paths);
        await nas.drain();
        demand.pause();
        expect(armed(), isEmpty);
        demand.resume();
        await nas.drain();
        expect(armed(), hasLength(1), reason: '回来后仍离线，重新设');
        demand.close();
        expect(armed(), isEmpty);

        final VideoSpecsDemand again = nas.openDemand();
        await again.want(paths);
        again.retry();
        await nas.drain();
        expect(armed(), hasLength(1));
        nas.dispose();
        expect(armed(), isEmpty);
        nas = VideoSpecsService(db);
      });

      test('暂停期间才读不到的：不设唤醒', () async {
        final List<String> paths = offline(3);
        final VideoSpecsDemand demand = nas.openDemand();
        final Future<void> want = demand.want(paths);
        demand.pause();
        await want;
        await nas.drain();
        expect(armed(), isEmpty);
      });

      test('查在不在线的当口接回来了：当场读到，不搁下', () async {
        final String path = offline(1).single;
        final VideoSpecsService flap = VideoSpecsService(
          db,
          probe: (String _) async => facts(),
          volumeOnline: (String _) async {
            back(path);
            return true;
          },
        );
        addTearDown(flap.dispose);
        await flap.openDemand().want(<String>[path]);
        await flap.drain();
        expect(flap.isResolved(path), isTrue);
      });

      test('库里有上次探到的：离线时照用，不盖掉', () async {
        final String path = writeFile('stored.mkv');
        await service.resolve(path);
        probed.clear();
        away(path);
        await nas.openDemand().want(<String>[path]);
        await nas.drain();
        expect(nas.specsFor(path)?.video?.resolutionLabel, '4K');
        expect(probed, isEmpty);
        expect(await db.videoFileSpec(rootRegistry.toStored(path)), isNotNull);
      });

      test('存储在线而文件没了：不拿旧规格充数', () async {
        final String path = writeFile('deleted.mkv');
        await service.resolve(path);
        File(path).deleteSync();
        online = true;
        await nas.openDemand().want(<String>[path]);
        await nas.drain();
        expect(nas.specsFor(path), isNull);
        expect(nas.isResolved(path), isFalse);
      });

      test('探到一半盘被拔了：不记成没有规格', () async {
        final String path = writeFile('pulled.mkv');
        final VideoSpecsService pulled = VideoSpecsService(
          db,
          probe: (String p) async {
            away(p);
            return VideoProbeFacts.empty;
          },
          volumeOnline: (String _) async => false,
        );
        addTearDown(pulled.dispose);
        await pulled.openDemand().want(<String>[path]);
        await pulled.drain();
        expect(pulled.isResolved(path), isFalse);
      });
    });

    test('探测流程自己抛异常：搁下，不空转', () async {
      final String path = writeFile('boom.mkv');
      File(path).deleteSync();
      int asked = 0;
      final VideoSpecsService broken = VideoSpecsService(
        db,
        probe: (String _) async => facts(),
        volumeOnline: (String _) async {
          // 修前会一直重来：第 50 次起放行，用例才停得下来。
          if (++asked < 50) throw StateError('boom');
          return false;
        },
      );
      addTearDown(broken.dispose);
      final VideoSpecsDemand demand = broken.openDemand();
      await demand.want(<String>[path]);
      await broken.drain();
      expect(asked, 1);
      expect(demand.contains(path), isTrue, reason: '仍欠着结论');
      expect(broken.isResolved(path), isFalse);

      demand.retry();
      await broken.drain();
      expect(asked, 2, reason: '明示再试才再来一次');
    });

    test('正在探时文件又被换掉：旧内容的结果作废，接着重探', () async {
      final String path = writeFile('racing.mkv');
      final Completer<void> gate = Completer<void>();
      final Completer<void> started = Completer<void>();
      int runs = 0;
      final VideoSpecsService racing = VideoSpecsService(
        db,
        probe: (String _) async {
          if (++runs == 1) {
            started.complete();
            await gate.future;
            return facts();
          }
          return facts(width: 1920, height: 1080);
        },
      );
      addTearDown(racing.dispose);
      final Future<VideoProbeFacts?> result = racing.resolve(path);
      await started.future;
      await racing.invalidate(path);
      gate.complete();
      expect((await result)?.video?.resolutionLabel, '1080p');
      expect(runs, 2);
    });

    test('文件原地换过、来源重扫认出来：已有的结论作废重探', () async {
      final String path = writeFile('swap.mkv');
      await seedBook('video/swap', path);
      await recheckVideoContentFingerprints(db, <String>{'video/swap'});
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(<String>[path]);
      await service.drain();
      expect(service.specsFor(path)?.video?.resolutionLabel, '4K');

      answers[path] = facts(width: 1920, height: 1080);
      service.retain(path);
      writeFile('swap.mkv', size: 4096);
      await recheckVideoContentFingerprints(db, <String>{'video/swap'});
      await untilReal(
        () =>
            probed.length >= 2 &&
            service.specsFor(path)?.video?.resolutionLabel == '1080p',
        what: '换过的文件重探出 1080p',
        timeout: const Duration(seconds: 20),
      );
      expect(probed, hasLength(2));
    });

    test('没有本机媒体字节的路径（.strm / DVD 标题 / 流）不起探测', () async {
      final String strm = writeFile('live.strm');
      final String dvd = dvdTitlePath('${tempDir.path}/Show', 1);
      const String stream = 'https://example.invalid/a.mkv';
      final VideoSpecsDemand demand = service.openDemand();
      await demand.want(<String>[strm, dvd, stream]);
      await service.prime(<String>[strm, dvd, stream]);
      await service.drain();
      expect(probed, isEmpty);
      for (final String path in <String>[strm, dvd, stream]) {
        expect(service.isResolved(path), isTrue, reason: path);
        expect(service.specsFor(path), isNull);
      }
    });
  });
}

/// 由用例手动触发的 [Timer]。
class _FakeTimer implements Timer {
  _FakeTimer(this.duration, this._onFire);

  final Duration duration;
  final void Function() _onFire;
  bool _active = true;

  void fire() {
    _active = false;
    _onFire();
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => _active ? 0 : 1;
}

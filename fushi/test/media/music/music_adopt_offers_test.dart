// 拍板台 GOQq6K6NOE：视频来源里发现音乐先问再收；每次扫描合并问一次，后台只发通知。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_adopt_offers.dart';
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/music_audio_roots.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:path/path.dart' as p;

void main() {
  late FushiDatabase db;
  late SourceLibraryRow owner;
  late List<PlannedMusicRoot> registered;
  late List<String> imported;
  late MusicAudioIntake intake;
  final String root = p.join(p.rootPrefix(p.current), 'media', 'Anime');
  String at(List<String> parts) => p.joinAll(<String>[root, ...parts]);
  String norm(String path) => normalizeSourceRootPath(path, transport: 'local');

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    registered = <PlannedMusicRoot>[];
    imported = <String>[];
    intake = MusicAudioIntake(
      db,
      dirExists: (_) => true,
      importFile: (String path, {bool recursive = false}) async {
        imported.add(path);
        return null;
      },
      registerSource:
          ({
            required String rootPath,
            required bool recursive,
            required int ownerSourceId,
          }) async {
            registered.add((rootPath: rootPath, recursive: recursive));
            return null;
          },
    );
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Anime',
        mediaKind: 'video',
        rootPath: norm(root),
        createdAt: 1,
      ),
    );
    owner = (await db.getMediaSourceById(id))!;
  });
  tearDown(() => db.close());

  final String ost = at(<String>['Drama', 'Disc1', '01.mp3']);
  final String drama = at(<String>['Drama']);

  Future<MusicAudioIntakeResult> scan({
    List<String>? audio,
    bool oneShot = false,
    bool reconcile = true,
  }) => intake.adoptVideoSourceAudio(
    consent: MusicAdoptConsent.byPreference,
    owner: owner,
    audioPaths: audio ?? <String>[ost],
    videoMediaDirs: <String>[
      at(<String>['Show']),
    ],
    reconcile: reconcile,
    oneShot: oneShot,
  );

  MusicAdoptOffers offers() => MusicAdoptOffers.of(db);

  test('by default a discovered folder waits for an answer; joining registers '
      'it once', () async {
    final MusicAudioIntakeResult r = await scan();
    expect(registered, isEmpty);
    expect(r.registeredRoots, isEmpty);
    expect(r.offeredRoots.single.rootPath, drama);
    final MusicAdoptOffer offer = offers().pending.single;
    expect(offer.ownerLabel, 'Anime');
    expect(offer.trackCount, 1);

    // 没答就再扫一次：还是同一处，不会变成两条。
    await scan();
    expect(offers().pending, hasLength(1));

    expect(await intake.acceptOffers(offers().pending), isEmpty);
    expect(registered.single.rootPath, drama);
    expect(offers().isEmpty, isTrue);
  });

  test('declining is remembered for that folder and lifted by adding it by '
      'hand', () async {
    await scan();
    await intake.declineOffers(offers().pending, remember: false);
    expect(offers().isEmpty, isTrue);
    await scan();
    expect(offers().isEmpty, isTrue);
    expect(registered, isEmpty);

    await db.clearMusicAutoSourceDismissalsForRoot(norm(drama));
    await scan();
    expect(offers().pending, hasLength(1));
  });

  test('"never from now on" changes the setting only, so switching back '
      'still finds the folder', () async {
    await scan();
    await intake.declineOffers(offers().pending, remember: true);
    await db.setPref('music_adopt_discovered', 'never');
    await scan();
    expect(offers().isEmpty, isTrue);
    expect(registered, isEmpty);

    await db.setPref('music_adopt_discovered', 'always');
    await scan();
    expect(registered.single.rootPath, drama);
    expect(offers().isEmpty, isTrue);
  });

  test(
    'audio already kept in the video library moves over without asking',
    () async {
      await intake.adoptVideoSourceAudio(
        consent: MusicAdoptConsent.given,
        owner: owner,
        audioPaths: <String>[ost],
        videoMediaDirs: const <String>[],
      );
      expect(registered, hasLength(1));
      expect(offers().isEmpty, isTrue);
    },
  );

  test(
    'a one-time video import is asked about too and imported once',
    () async {
      await scan(oneShot: true, reconcile: false);
      expect(imported, isEmpty);
      // 临时来源行扫完就删。
      await db.deleteMediaSource(owner.id);
      await intake.acceptOffers(offers().pending);
      expect(imported.single, drama);
      expect(registered, isEmpty);
    },
  );

  test('a complete scan drops questions about folders that are gone; a '
      'partial one keeps them', () async {
    await scan();
    await scan(audio: const <String>[], reconcile: false);
    expect(offers().pending, hasLength(1));
    await scan(audio: const <String>[]);
    expect(offers().isEmpty, isTrue);
  });

  test('an answer after the video source was removed adds nothing', () async {
    await scan();
    final List<MusicAdoptOffer> asked = offers().pending;
    await db.deleteMediaSource(owner.id);
    await intake.acceptOffers(asked);
    expect(registered, isEmpty);
    expect(offers().isEmpty, isTrue);
  });

  test('one question per scan started by the user; background scans only '
      'announce new finds', () async {
    int asked = 0;
    int announced = 0;
    final sub = offers().background.listen((_) => announced++);
    await offers().scanAsking(
      () async {
        await offers().scanAsking(
          scan,
          ask: () {
            asked++;
            return true;
          },
        );
        await scan(
          audio: <String>[
            ost,
            at(<String>['OVA CD', '01.flac']),
          ],
        );
      },
      ask: () {
        asked++;
        return true;
      },
    );
    await pumpEventQueue();
    expect(asked, 1);
    expect(announced, 0);
    expect(offers().pending, hasLength(2));

    // 后台再扫到同样的：提过了，不再打扰。
    await scan(
      audio: <String>[
        ost,
        at(<String>['OVA CD', '01.flac']),
      ],
    );
    await pumpEventQueue();
    expect(announced, 0);

    offers().settle(offers().pending);
    await scan();
    await pumpEventQueue();
    expect(announced, 1);

    // 页面已经走了：问不了就改成提醒。
    await offers().scanAsking(scan, ask: () => false);
    await pumpEventQueue();
    expect(announced, 2);
    await sub.cancel();
  });
}

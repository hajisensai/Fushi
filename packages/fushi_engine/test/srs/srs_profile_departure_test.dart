// 删 Profile 之后给同步对端的离开通知（反馈 qnvdPQBWoF）：删除只清本机，别的设备的数据不动、只得到一次提醒。
// 这里经真实的本机目录后端（LocalDirectoryAssetStore，与互联 host 目录 / 文件夹位置同一份格式）走完
// 「离开的一方投递 → 留下的一方读到 → 确认后不再提醒」，并钉住：不是成员不写、没有别的设备不写、
// 段不动、坏通知不认、加入之前的旧通知不提醒。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:fushi_engine/srs/srs_profile_link.dart'
    show kSrsProfileInfoName, srsListRemoteProfiles, srsV2WriterName;
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart' show kSrs4Root;
import 'package:fushi_engine/sync/local_directory_asset_store.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String kDir = '01928c3e-0000-7000-8000-00000000000a';
const String kGone = '01928c3e-1111-7000-8000-0000000000a1';
const String kStay = '01928c3e-2222-7000-8000-0000000000b2';

void main() {
  late Directory tmp;
  late Directory root;
  late LocalDirectoryAssetStore location;
  late DateTime now;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_srs_departure_');
    root = Directory(p.join(tmp.path, 'location'))..createSync();
    location = LocalDirectoryAssetStore(root);
    now = DateTime(2026, 12, 14, 10);
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  Directory collectionDir([String dir = kDir]) =>
      Directory(p.join(root.path, kSrsSync2Namespace, dir));

  Directory deviceDir(String device, [String dir = kDir]) =>
      Directory(p.join(collectionDir(dir).path, kSrs4Root, 'devices', device));

  /// 集合目录里的一台设备：一个段 + 说明文件。
  void seedDevice(String device, {String dir = kDir}) {
    final Directory d = deviceDir(device, dir)..createSync(recursive: true);
    File(p.join(d.path, 'seg-000001.bin')).writeAsBytesSync(<int>[1, 2, 3]);
    File(p.join(d.path, kSrsProfileInfoName)).writeAsStringSync(
      jsonEncode(<String, Object?>{'name': 'Default', 'hasNotes': true}),
    );
    File(
      p.join(collectionDir(dir).path, kSrs4Root, 'meta.json'),
    ).writeAsStringSync(jsonEncode(<String, Object?>{'collection': 'c-$dir'}));
  }

  File noticeFile(String device, [String dir = kDir]) => File(
    p.join(collectionDir(dir).path, '$kSrsLeaveNoticePrefix$device.json'),
  );

  SrsProfileDeparture departure({
    String device = kGone,
    String dir = kDir,
    int? at,
  }) => SrsProfileDeparture(
    dir: dir,
    device: device,
    deviceName: 'Pixel 9',
    profileName: '日语',
    at: at ?? now.millisecondsSinceEpoch,
  );

  SrsDepartureLedger ledgerAt(String name) => SrsDepartureLedger(
    file: () async => File(p.join(tmp.path, name, 'srs_departures.json')),
    clock: () => now,
  );

  group('srsWriteLeaveNotice', () {
    test('集合目录不在这个位置上：什么都不写、不建目录', () async {
      expect(await srsWriteLeaveNotice(location, departure()), isFalse);
      expect(collectionDir().existsSync(), isFalse);
    });

    test('本机不是这个目录的成员：不写', () async {
      seedDevice(kStay);
      expect(await srsWriteLeaveNotice(location, departure()), isFalse);
      expect(noticeFile(kGone).existsSync(), isFalse);
    });

    test('目录里只有本机一台设备：不写，说明文件留着（那份可能是唯一的副本）', () async {
      seedDevice(kGone);
      expect(await srsWriteLeaveNotice(location, departure()), isFalse);
      expect(noticeFile(kGone).existsSync(), isFalse);
      expect(
        File(p.join(deviceDir(kGone).path, kSrsProfileInfoName)).existsSync(),
        isTrue,
      );
    });

    test('有别的设备：放通知、删本机说明文件；段与别的设备的一切不动', () async {
      seedDevice(kGone);
      seedDevice(kStay);
      expect(await srsWriteLeaveNotice(location, departure()), isTrue);
      expect(
        jsonDecode(noticeFile(kGone).readAsStringSync()),
        departure().toJson(),
      );
      expect(
        File(p.join(deviceDir(kGone).path, kSrsProfileInfoName)).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(deviceDir(kGone).path, 'seg-000001.bin')).readAsBytesSync(),
        <int>[1, 2, 3],
      );
      expect(
        File(p.join(deviceDir(kStay).path, kSrsProfileInfoName)).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(deviceDir(kStay).path, 'seg-000001.bin')).existsSync(),
        isTrue,
      );
      // 再投一次结果相同（同名先删后写）。
      expect(await srsWriteLeaveNotice(location, departure()), isTrue);
      expect(
        collectionDir()
            .listSync()
            .whereType<File>()
            .map((File f) => p.basename(f.path))
            .toList(),
        <String>['$kSrsLeaveNoticePrefix$kGone.json'],
      );
    });

    test('离开之后别的设备不再把它算成集合成员；通知文件不被当成写入者', () async {
      seedDevice(kGone);
      seedDevice(kStay);
      await srsWriteLeaveNotice(location, departure());
      final remote = await srsListRemoteProfiles(location, tempDir: tmp);
      expect(remote.single.uid, kDir);
      expect(remote.single.writers, <String>[srsV2WriterName(kStay)]);
    });
  });

  group('srsReadLeaveNotices', () {
    test('读出通知；目录以实际所在目录为准', () async {
      seedDevice(kStay);
      noticeFile(kGone).writeAsStringSync(
        jsonEncode(<String, Object?>{
          ...departure().toJson(),
          'dir': 'somewhere-else',
        }),
      );
      final List<SrsProfileDeparture> read = await srsReadLeaveNotices(
        location,
        kDir,
        tempDir: tmp,
      );
      expect(read.single.dir, kDir);
      expect(read.single.device, kGone);
      expect(read.single.deviceName, 'Pixel 9');
      expect(read.single.profileName, '日语');
      expect(read.single.at, now.millisecondsSinceEpoch);
    });

    test('坏通知不认：半截 JSON、文件名与设备对不上、形状不对、过大、控制字符与超长文本', () async {
      seedDevice(kStay);
      noticeFile('half').writeAsStringSync('{"v":1,"device":');
      noticeFile('renamed').writeAsStringSync(jsonEncode(departure().toJson()));
      noticeFile('shape').writeAsStringSync(
        jsonEncode(<String, Object?>{'device': 'shape', 'at': 'yesterday'}),
      );
      noticeFile('huge').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'device': 'huge',
          'at': 5,
          'profile': 'x' * (80 * 1024),
        }),
      );
      noticeFile('ok').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'device': 'ok',
          'at': 5,
          'deviceName': 'a\u0000b\n${'c' * 200}',
          'profile': 7,
        }),
      );
      final List<SrsProfileDeparture> read = await srsReadLeaveNotices(
        location,
        kDir,
        tempDir: tmp,
      );
      expect(read.map((SrsProfileDeparture d) => d.device), <String>['ok']);
      expect(read.single.deviceName, 'ab${'c' * (kSrsLeaveNoticeTextMax - 2)}');
      expect(read.single.profileName, '');
    });

    test('目录不在：空', () async {
      expect(await srsReadLeaveNotices(location, kDir), isEmpty);
    });
  });

  group('SrsDepartureLedger', () {
    test('发件箱按位置记查过没有，重开进程还在；过期作废', () async {
      final SrsDepartureLedger a = ledgerAt('a');
      await a.addPending(departure());
      expect((await a.pendingFor('loc-1')).single.key, departure().key);
      await a.markChecked(departure(), 'loc-1');
      final SrsDepartureLedger reopened = ledgerAt('a');
      expect(await reopened.pendingFor('loc-1'), isEmpty);
      expect((await reopened.pendingFor('loc-2')).single.key, departure().key);
      now = now.add(kSrsDepartureRetention + const Duration(minutes: 1));
      expect(await reopened.pendingFor('loc-2'), isEmpty);
    });

    test('已读集合重开进程还在；文件坏了从空开始', () async {
      final SrsDepartureLedger a = ledgerAt('a');
      await a.acknowledge(<SrsProfileDeparture>[departure()]);
      expect(await ledgerAt('a').seen(), <String>{departure().key});
      File(
        p.join(tmp.path, 'a', 'srs_departures.json'),
      ).writeAsStringSync('{"pending":[');
      expect(await ledgerAt('a').seen(), isEmpty);
      expect(await ledgerAt('a').pendingFor('loc-1'), isEmpty);
    });
  });

  group('SrsProfileDepartures', () {
    late List<List<SrsProfileDeparture>> told;
    late SrsProfileDepartures gone;
    late SrsProfileDepartures stay;

    SrsProfileDepartures stayer() => SrsProfileDepartures(
      ledger: ledgerAt('stay'),
      onNotices: told.add,
      clock: () => now,
    );

    setUp(() {
      told = <List<SrsProfileDeparture>>[];
      gone = SrsProfileDepartures(
        ledger: ledgerAt('gone'),
        onNotices: (_) => fail('the leaving device has nothing to be told'),
        clock: () => now,
      );
      stay = stayer();
      seedDevice(kGone);
      seedDevice(kStay);
    });

    /// 留下的那台设备在位置上跑完一轮。
    Future<void> stayRound(SrsProfileDepartures d, {int? joinedAt = 0}) =>
        d.exchange(
          location,
          directoryKey: 'loc-1',
          dir: kDir,
          device: kStay,
          joinedAt: joinedAt,
        );

    test('离开的一方下一轮同步投递，留下的一方得到一次提醒，确认后不再提醒', () async {
      await gone.record(departure());
      // 删掉的那份 profile 已经没了：这一轮是离开的设备上别的 profile（别的集合）在同一个位置上同步。
      await gone.exchange(
        location,
        directoryKey: 'loc-1',
        dir: 'another-collection',
        device: 'another-device',
        joinedAt: 0,
      );
      expect(noticeFile(kGone).existsSync(), isTrue);
      expect(await ledgerAt('gone').pendingFor('loc-1'), isEmpty);

      await stayRound(stay);
      expect(told.single.single.key, departure().key);
      expect(stay.notices.single.deviceName, 'Pixel 9');
      // 没确认：换一个进程再读还提醒。
      told.clear();
      await stayRound(stayer());
      expect(told.single.single.key, departure().key);

      await stay.acknowledge(stay.notices);
      expect(stay.notices, isEmpty);
      told.clear();
      await stayRound(stayer());
      expect(told, isEmpty);
    });

    test('留下的设备的数据一行都不删', () async {
      await gone.record(departure());
      await gone.exchange(
        location,
        directoryKey: 'loc-1',
        dir: null,
        device: null,
        joinedAt: null,
      );
      await stayRound(stay);
      await stay.acknowledge(stay.notices);
      expect(
        File(p.join(deviceDir(kStay).path, 'seg-000001.bin')).readAsBytesSync(),
        <int>[1, 2, 3],
      );
      expect(
        File(p.join(deviceDir(kGone).path, 'seg-000001.bin')).existsSync(),
        isTrue,
      );
    });

    test('本机自己的通知、本机加入之前的通知、还没定下集合时：不提醒', () async {
      noticeFile(
        kStay,
      ).writeAsStringSync(jsonEncode(departure(device: kStay).toJson()));
      noticeFile(kGone).writeAsStringSync(jsonEncode(departure().toJson()));
      await stayRound(stay, joinedAt: now.millisecondsSinceEpoch + 1);
      expect(told, isEmpty);
      await stayRound(stayer(), joinedAt: null);
      expect(told, isEmpty);
      await stayRound(stayer(), joinedAt: now.millisecondsSinceEpoch);
      expect(told.single.single.device, kGone);
    });

    test('同一个位置上读通知按间隔节流；发件箱不受节流影响', () async {
      await stayRound(stay);
      expect(told, isEmpty);
      noticeFile(kGone).writeAsStringSync(jsonEncode(departure().toJson()));
      await stayRound(stay);
      expect(told, isEmpty);
      // 节流期内本机又删了一份 profile：照样投递。
      seedDevice('own-old', dir: 'other-dir');
      seedDevice('peer', dir: 'other-dir');
      await stay.record(departure(device: 'own-old', dir: 'other-dir'));
      await stayRound(stay);
      expect(noticeFile('own-old', 'other-dir').existsSync(), isTrue);
      now = now.add(kSrsLeaveNoticeReadInterval);
      await stayRound(stay);
      expect(told.single.single.device, kGone);
    });
  });
}

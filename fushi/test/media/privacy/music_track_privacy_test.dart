// 「能否自动交给外部服务 / 能否本机留痕」的唯一判据（music_track_privacy.dart），与各消费端都经它判的守卫。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show InterconnectMusicHosts;
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/music_plugin_identity.dart'
    show musicPluginTrackPath;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show fushiHostMusicTrackPath;
import 'package:fushi_engine/privacy/media_lock.dart';

class _Hosts extends InterconnectMusicHosts {
  _Hosts() : super(() => throw StateError('unexpected network request'));

  @override
  bool isTransient(String hostId, String trackUid) => trackUid == 'secret';
}

void main() {
  test('来源：普通 / 上锁插件 / 临时授权 / 说不清', () {
    final InterconnectMusicHosts? before = InterconnectMusicHosts.instance;
    InterconnectMusicHosts.instance = _Hosts();
    addTearDown(() => InterconnectMusicHosts.instance = before);
    MusicTrackPrivacy of(String path) => MusicTrackPrivacy.ofSource(
      path,
      isPluginLocked: (String id) => id == 'locked',
    );

    final MusicTrackPrivacy plain = of('/m/a.flac');
    expect(plain.mayAutoShare, isTrue);
    expect(plain.mayLeaveTrace, isTrue);
    expect(of(musicPluginTrackPath('open', 't')).mayAutoShare, isTrue);

    final MusicTrackPrivacy plugin = of(musicPluginTrackPath('locked', 't'));
    expect(plugin.mayAutoShare, isFalse);
    expect(plugin.mayLeaveTrace, isTrue, reason: '上锁只管外发，本机照常记');

    final MusicTrackPrivacy transient = of(
      fushiHostMusicTrackPath('host', 'secret'),
    );
    expect(transient.mayAutoShare, isFalse);
    expect(transient.mayLeaveTrace, isFalse);
    expect(of(fushiHostMusicTrackPath('host', 'open')).mayAutoShare, isTrue);

    expect(MusicTrackPrivacy.unknown.mayAutoShare, isFalse);
    expect(MusicTrackPrivacy.unknown.mayLeaveTrace, isFalse);
  });

  test('曲库的锁：快照没读到按上锁算；没入库的曲目按给出的专辑判', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final MusicTrackPrivacy source = MusicTrackPrivacy.ofSource(
      '/m/a.flac',
      isPluginLocked: null,
    );
    expect(
      source.withLibraryLocks(null, trackUid: 't', albumUid: null).mayAutoShare,
      isFalse,
    );
    expect(
      source
          .withLibraryLocks(
            MediaLockSnapshot.none,
            trackUid: 't',
            albumUid: 'vault',
          )
          .mayAutoShare,
      isTrue,
    );

    Future<bool> may(String? album) async => (await MusicTrackPrivacy.load(
      db,
      trackUid: 't',
      path: '/m/a.flac',
      albumUid: album,
    )).mayAutoShare;
    expect(await may('vault'), isTrue);
    await db.setMediaLocked(TagHostKind.musicAlbum, 'vault', true);
    expect(await may('vault'), isFalse);
    expect(await may('other'), isTrue);

    final bool Function(String? albumUid) albums =
        await MusicTrackPrivacy.albumsMayAutoShare(db);
    expect(albums('vault'), isFalse);
    expect(albums('other'), isTrue);
    expect(albums(null), isTrue);
  });

  test('守卫：音乐的锁与临时授权只在判据里拼，新消费端经 MusicTrackPrivacy', () {
    // 值写明为什么不属于「自动外发 / 留痕」。
    const Map<String, String> allowed = <String, String>{
      'lib/src/media/privacy/music_track_privacy.dart': '判据本身',
      'lib/src/media/privacy/media_visibility.dart': 'app 内显示（认会话解锁）',
      'lib/src/media/music/music_remote_tracks.dart': '临时授权的定义与入库身份',
      'lib/src/media/music/music_session.dart': '重锁时把曲目清出队列',
      'lib/src/presence/presence_privacy.dart': 'Discord 动态闸，另并私密 / NSFW，更严',
      'lib/src/ops/ctl_music_import_routes.dart': '本机控制通道的可见性',
      'lib/src/ops/ctl_music_routes.dart': '本机控制通道的可见性',
      'lib/src/ops/music_ctl_privacy.dart': '本机控制通道的可见性',
      'lib/src/sync/online_library_items.dart': '自己设备之间的同步范围',
      'lib/src/sync/settings_sync.dart': '自己设备之间的同步范围',
    };
    final RegExp raw = RegExp(
      r'\bisTransientMusicPath\(|isMediaLocked\(\s*TagHostKind\.musicAlbum|'
      r'\bisMusicAlbumLocked\(|\bisMusicTrackLocked\(|'
      r'lockedEntryKeys\(\s*TagHostKind\.musicAlbum|\blockedMusicPluginIds\(',
    );
    final Set<String> found = <String>{
      for (final FileSystemEntity e in Directory(
        'lib',
      ).listSync(recursive: true))
        if (e is File &&
            e.path.endsWith('.dart') &&
            raw.hasMatch(e.readAsStringSync()))
          e.path.replaceAll(r'\', '/'),
    };
    expect(
      found.difference(allowed.keys.toSet()),
      isEmpty,
      reason: '自动外发 / 本机留痕请用 MusicTrackPrivacy，不要自己拼锁',
    );
    expect(allowed.keys.toSet().difference(found), isEmpty, reason: '豁免已过时');
  });
}

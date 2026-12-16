import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_music/fushi_music.dart';
import 'package:test/test.dart';

import 'plugin_host_test.dart'
    show
        buildPlugin,
        manifest,
        fakePublicResolve,
        noRedirectProbe,
        testVaultKey;

/// 只读能力结果缓存（[MusicPluginResultCache]）：取到新结果后落盘，`cachedXxx` 读回并照常
/// 解析与核对封面；登录状态变化、重装、卸载清空；条数封顶；坏文件当没有。
/// 每次调用的标题带调用次数，区分「缓存」与「新取」。
const String cacheJs = r'''
let n = 0;
const ok = 'https://p1.cdn.example.com/';
const evil = 'https://evil.com/';
module.exports = {
  search() { return { items: [], hasMore: false }; },
  album(a) { n++; return { album: { id: a.id, title: 'A' + n, coverUrl: ok + 'a.jpg' },
                           tracks: [{ id: '1', title: 'T' }] }; },
  playlist(a) {
    n++;
    return { playlist: { id: a.id, title: 'P' + n, coverUrl: evil + 'p.jpg' },
             tracks: [{ id: 't1', title: 'S' + n, coverUrl: ok + 't.jpg' }, { id: 't2', title: 'X' }] };
  },
  artist(a) { n++; return { artist: { id: a.id, name: 'N' + n }, tracks: [] }; },
  home() {
    n++;
    return { sections: [{ id: 's', title: 'H' + n, kind: 'tracks', items: [{ id: '1', title: 'T' }] }] };
  },
  account() { return { loggedIn: false }; },
  login(a) {
    if (a.op === 'methods') return { methods: [{ id: 'f', type: 'form', label: 'x' }] };
    if (a.op === 'logout') return null;
    return { state: 'done' };
  },
};
''';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('fmp-cache-'));
  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  const String id = 'moe.test.fake';

  Uint8List pluginZip({String version = '1.2.3'}) => buildPlugin(
    <String, Object?>{
      ...manifest(
        caps: const <String>[
          'search',
          'album',
          'playlist',
          'artist',
          'home',
          'login',
          'account',
        ],
        perms: const <String>['network', 'credentials'],
      ),
      'version': version,
    },
    <String, String>{'main.js': cacheJs},
  );

  Future<(MusicPluginManager, MusicPluginSource)> install() async {
    final MusicPluginManager m = MusicPluginManager(
      ensureWritable: (String _) {},
      rootDir: root,
      vaultKey: testVaultKey,
      httpClientFactory: HttpClient.new,
      resolver: fakePublicResolve,
      mediaProbe: noRedirectProbe,
      log: (_, _, _) {},
    );
    final Uint8List zip = pluginZip();
    await m.install(zip, (await m.inspect(zip)).digest);
    return (m, m.source(id));
  }

  /// 新结果的缓存在后台写：等到文件出现。
  Future<void> settled(MusicPluginManager m, String key) async {
    final File f = File('${m.resultCache.root.path}/$id/$key.json');
    for (int i = 0; i < 200 && !f.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(f.existsSync(), isTrue, reason: '缓存文件 $key 没写出来');
  }

  test('歌单：没取过时没有缓存；取过后读回上次的结果，封面照常核对', () async {
    final (MusicPluginManager m, MusicPluginSource src) = await install();
    expect(await src.cachedPlaylist('9'), isNull);

    final ({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})
    fresh = await src.playlist('9');
    expect(fresh.playlist.title, 'P1');
    await settled(m, 'playlist_9');

    final ({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})?
    cached = await src.cachedPlaylist('9');
    expect(cached, isNotNull);
    expect(cached!.playlist.title, 'P1', reason: '读缓存不调插件');
    expect(cached.playlist.coverUrl, isNull, reason: '越权封面在缓存里同样清空');
    expect(cached.tracks.map((MusicPluginTrack t) => t.title), <String>[
      'S1',
      'X',
    ]);
    expect(cached.tracks.first.coverUrl, 'https://p1.cdn.example.com/t.jpg');
    expect(await src.cachedPlaylist('10'), isNull, reason: '按 id 分开');

    // 再取一次新的：缓存跟着更新。
    expect((await src.playlist('9')).playlist.title, 'P2');
    for (int i = 0; i < 200; i++) {
      if ((await src.cachedPlaylist('9'))!.playlist.title == 'P2') break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect((await src.cachedPlaylist('9'))!.playlist.title, 'P2');
    await m.dispose();
  });

  test('专辑 / 艺人 / 推荐页同样缓存', () async {
    final (MusicPluginManager m, MusicPluginSource src) = await install();
    await src.album('a');
    await src.artist('r');
    await src.home();
    await settled(m, 'album_a');
    await settled(m, 'artist_r');
    await settled(m, 'home');
    expect((await src.cachedAlbum('a'))!.album.title, 'A1');
    expect((await src.cachedArtist('r'))!.artist.name, 'N2');
    expect((await src.cachedHome())!.single.title, 'H3');
    await m.dispose();
  });

  test('登录 / 退出、重装、卸载清空该插件的缓存', () async {
    final (MusicPluginManager m, MusicPluginSource src) = await install();
    Future<void> warm() async {
      await src.playlist('9');
      await settled(m, 'playlist_9');
    }

    await warm();
    await src.logout();
    expect(await src.cachedPlaylist('9'), isNull, reason: '退出');

    await warm();
    await src.loginSubmit('f', null, 'windows', action: 'a', inputs: const {});
    expect(await src.cachedPlaylist('9'), isNull, reason: '登录');

    await warm();
    await src.loginMethods('windows');
    expect(await src.cachedPlaylist('9'), isNotNull, reason: '只列登录方式不清');

    final Uint8List v2 = pluginZip(version: '1.2.4');
    await m.install(v2, (await m.inspect(v2)).digest);
    expect(await src.cachedPlaylist('9'), isNull, reason: '重装（升级）');

    await warm();
    await m.uninstall(id);
    expect(
      Directory('${m.resultCache.root.path}/$id').existsSync(),
      isFalse,
      reason: '卸载',
    );
    await m.dispose();
  });

  test('坏文件当没有并删掉；条数超上限删最旧的', () async {
    final Directory cacheRoot = Directory('${root.path}/c');
    final MusicPluginResultCache cache = MusicPluginResultCache(cacheRoot);
    final File broken = File('${cacheRoot.path}/p/k.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"half":');
    expect(await cache.read('p', 'k'), isNull);
    expect(broken.existsSync(), isFalse);

    const int max = MusicPluginResultCache.maxEntriesPerPlugin;
    for (int i = 0; i < max; i++) {
      await cache.write('p', 'e$i', <String, Object?>{'i': i}, generation: 0);
    }
    // 让第 0 条最旧（文件时间精度不一定到毫秒）。
    File(
      '${cacheRoot.path}/p/e0.json',
    ).setLastModifiedSync(DateTime.now().subtract(const Duration(days: 1)));
    await cache.write('p', 'new', const <String, Object?>{
      'i': -1,
    }, generation: 0);
    expect(await cache.read('p', 'e0'), isNull, reason: '最旧的被删');
    expect(await cache.read('p', 'e1'), <String, Object?>{'i': 1});
    expect(await cache.read('p', 'new'), <String, Object?>{'i': -1});
    expect(
      Directory('${cacheRoot.path}/p').listSync().whereType<File>().length,
      max,
    );
  });

  test('取结果期间被清过（登录状态变了）的结果不写', () async {
    final MusicPluginResultCache cache = MusicPluginResultCache(
      Directory('${root.path}/c'),
    );
    final int before = cache.generationOf('p');
    await cache.clear('p');
    await cache.write('p', 'k', const <String, Object?>{
      'old': true,
    }, generation: before);
    expect(await cache.read('p', 'k'), isNull);
    await cache.write('p', 'k', const <String, Object?>{
      'new': true,
    }, generation: cache.generationOf('p'));
    expect(await cache.read('p', 'k'), <String, Object?>{'new': true});
  });

  test('键：普通 id 直接用，其余转十六进制，不会拼出路径', () {
    expect(MusicPluginResultCache.keyOf('home'), 'home');
    expect(MusicPluginResultCache.keyOf('playlist', '123'), 'playlist_123');
    final String odd = MusicPluginResultCache.keyOf('playlist', '../x/中');
    expect(odd, matches(RegExp(r'^playlist_x[0-9a-f]+$')));
    final String long = MusicPluginResultCache.keyOf('album', 'é' * 200);
    expect(long.length, lessThan(140));
    expect(long, matches(RegExp(r'^album_x[0-9a-f_]+$')));
  });
}

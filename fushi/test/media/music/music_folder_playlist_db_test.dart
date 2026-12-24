import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi/src/media/music/music_folder_playlist.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

/// BUG-6292：按目录生成歌单要收齐目录下的在库曲目。真原生扫描 + 真来源登记，样本音频取
/// native/fushi_music/tests/fixtures/library。
String _fixtureAlbum() {
  Directory dir = Directory.current.absolute;
  for (int i = 0; i < 6; i++) {
    final Directory c = Directory(
      p.joinAll(<String>[
        dir.path,
        'native',
        'fushi_music',
        'tests',
        'fixtures',
        'library',
        'Album A',
      ]),
    );
    if (c.existsSync()) return c.path;
    dir = dir.parent;
  }
  throw StateError('fixtures not found');
}

void main() {
  late FushiDatabase db;
  late Directory temp;
  late String music;
  late MusicAudioIntake intake;

  void put(String relative) {
    final File to = File(p.join(music, relative));
    to.parent.createSync(recursive: true);
    final String source = p.extension(relative) == '.mp3'
        ? '02 Second Song.mp3'
        : '01 First Song.flac';
    File(p.join(_fixtureAlbum(), source)).copySync(to.path);
  }

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    temp = Directory.systemTemp.createTempSync('fushi_folder_pl_');
    music = p.join(temp.path, 'Music');
    put('A/1.flac');
    put('A/2.mp3');
    put('AB/other.flac');
    put('B/1.flac');
    intake = MusicAudioIntake(db);
  });

  tearDown(() async {
    await db.close();
    temp.deleteSync(recursive: true);
  });

  Future<MusicFolderImport> add(String path) async {
    final MusicFolderImport r = await intake.importMusicFolder(path);
    expect(r.error, isNull);
    return r;
  }

  /// 与音乐页「按目录生成歌单」同一串调用；返回歌单里的文件（相对音乐根）。
  Future<List<String>> folderPlaylist(String path) async {
    final MusicFolderImport r = await intake.importMusicFolder(
      path,
      reuseCovering: true,
    );
    expect(r.error, isNull);
    final MusicPlaylistRow? created = await createMusicFolderPlaylist(
      db,
      root: r.rootPath,
    );
    if (created == null) return const <String>[];
    expect(created.name, p.basename(path));
    return <String>[
      for (final MusicPlaylistEntryRow e in await db.listMusicPlaylistEntries(
        created.playlistUid,
      ))
        p.posix.joinAll(
          p.split(
            p.relative(
              rootRegistry.resolve((await db.getMusicTrack(e.trackUid))!.path),
              from: music,
            ),
          ),
        ),
    ];
  }

  Future<List<MediaSourceRow>> sources() => db.getMediaSourcesByKind('music');

  test('nested sources: the parent folder keeps the tracks the child source '
      'took over, and the child folder keeps those the parent owns', () async {
    final String a = p.join(music, 'A');
    await add(music);
    await add(a);
    final int parentId = (await sources())
        .firstWhere((MediaSourceRow s) => p.equals(s.rootPath, music))
        .id;
    expect(
      await db.listMusicTracks(sourceId: parentId),
      hasLength(2),
      reason: '前提：A 下的两首已归子目录来源名下',
    );

    expect(await folderPlaylist(music), <String>[
      'A/1.flac',
      'A/2.mp3',
      'AB/other.flac',
      'B/1.flac',
    ]);
    // 根重扫之后归属又回到上层来源；子目录歌单仍收齐，且不混进同前缀的 AB。
    expect(await folderPlaylist(a), <String>['A/1.flac', 'A/2.mp3']);
  });

  test('an already registered folder is rescanned, so files added since the '
      'last scan are included', () async {
    await add(music);
    put('B/2.flac');
    expect(await folderPlaylist(music), contains('B/2.flac'));
    expect(await sources(), hasLength(1));

    // 「添加文件夹」/ 拖放撞上已登记目录：同样重扫，不只报重复。
    put('B/3.flac');
    final MusicFolderImport again = await add(music);
    expect(again.alreadyCovered, isTrue);
    expect(await db.listMusicTracks(), hasLength(6));
  });

  test('a subfolder of a recursive source rescans that source instead of '
      'registering a nested one', () async {
    await add(music);
    put('A/3.flac');
    expect(await folderPlaylist(p.join(music, 'A')), <String>[
      'A/1.flac',
      'A/2.mp3',
      'A/3.flac',
    ]);
    expect(await sources(), hasLength(1));
  });

  test('a folder is appended to an existing playlist in folder order, '
      'skipping tracks it already has', () async {
    await add(music);
    final Map<String, String> uidOf = <String, String>{
      for (final MusicTrackRow r in await db.listMusicTracks())
        p
                .relative(rootRegistry.resolve(r.path), from: music)
                .replaceAll(r'\', '/'):
            r.trackUid,
    };
    final MusicPlaylistRow list = await db.createMusicPlaylist(
      'Mine',
      at: 1,
      trackUids: <String>[uidOf['B/1.flac']!, uidOf['A/2.mp3']!],
    );
    Future<List<String>> uids() async => <String>[
      for (final MusicPlaylistEntryRow e in await db.listMusicPlaylistEntries(
        list.playlistUid,
      ))
        e.trackUid,
    ];
    final int added = await appendMusicFolderToPlaylist(
      db,
      root: music,
      playlistUid: list.playlistUid,
    );
    expect(added, 2);
    expect(await uids(), <String?>[
      uidOf['B/1.flac'],
      uidOf['A/2.mp3'],
      uidOf['A/1.flac'],
      uidOf['AB/other.flac'],
    ]);
    expect(
      await appendMusicFolderToPlaylist(
        db,
        root: music,
        playlistUid: list.playlistUid,
      ),
      0,
      reason: '再导一次不重复加',
    );
  });
}

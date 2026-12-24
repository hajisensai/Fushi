import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_folder_group_coordinator.dart';

import '../helpers/source_guard.dart';

/// Source guards for the 2026-06-08 video library naming batch (C):
/// ① 多集导入用「系列名」命名播放列表（非某一集文件名）。
/// ② 视频库卡片给播放列表（≥2 集）在封面下副行标集数，与单视频区分。
/// ③ 长按菜单加「重命名」。
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('① 文件夹/多集导入用系列名命名播放列表合集（非集文件名）', () async {
    // 唯一还按系列名建 playlist 合集的生产路径是来源库扫描后的归组协调器：直接跑它。
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final List<String> paths = <String>[
      for (int i = 1; i <= 3; i++) '/v/Some Show - 0$i.mkv',
    ];
    for (final String path in paths) {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: path,
          title: path,
          videoPath: rootRegistry.toStored(path),
        ),
      );
    }
    await VideoFolderGroupCoordinator(
      database: db,
      repository: VideoBookRepository(db),
    ).groupPaths(videoPaths: paths);
    final MediaCollectionRow made = (await db.getAllMediaCollections()).single;
    expect(made.name, 'Some Show', reason: '多集合集名应是系列名，不是某一集的文件名');
    expect(made.collectionType, 'playlist');
    expect(await db.getCollectionItems(made.id), hasLength(3));
  });

  test('② 视频库卡片用 playlistEpisodeCount 区分播放列表并在副行标集数', () {
    // 2026-10-25 库页材质定版（2abfd1327b）：封面上不再画任何角标，集数挪进封面
    // 下的副行（_buildCardWatchMeta）。不变式没变——播放列表（≥2 集）必须与单视频
    // 可区分、并显示集数——标的从角标挪到副行，断言随之重指。
    final String src = compactCode(
      read('lib/src/pages/implementations/home_video_page.dart'),
    );
    // ec348e9444（NSFW 封面模糊）起 `_buildCard` 只是 `MediaNsfwCoverScope` 外壳，
    // 卡片本体搬进 `_buildCardInner`：外壳必须委托本体，集数断言落在本体上。
    final String shell = compactCode(
      methodBody(
        read('lib/src/pages/implementations/home_video_page.dart'),
        'Widget _buildCard(',
      ),
    );
    expect(
      shell.contains('child:_buildCardInner(book,'),
      isTrue,
      reason: '_buildCard 只能是 NSFW 外壳，卡片本体必须委托给 _buildCardInner',
    );
    final String card = compactCode(
      methodBody(
        read('lib/src/pages/implementations/home_video_page.dart'),
        'Widget _buildCardInner(',
      ),
    );
    final String meta = compactCode(
      methodBody(
        read('lib/src/pages/implementations/home_video_page.dart'),
        'String? _buildCardWatchMeta(',
      ),
    );
    expect(
      card.contains(
        'finalintepisodeCount=playlistEpisodeCount(book.playlistJson);',
      ),
      isTrue,
      reason: '卡片需按 playlistEpisodeCount 判定是否播放列表',
    );
    expect(
      card.contains(
        'subtitle:_buildCardWatchMeta(book,episodeCount:episodeCount)',
      ),
      isTrue,
      reason: '卡片副行必须由 _buildCardWatchMeta 按集数生成',
    );
    expect(
      meta.contains('finalboolplaylist=episodeCount>=2;'),
      isTrue,
      reason: '≥2 集才算播放列表（单元素列表/单视频不标集数）',
    );
    expect(
      meta.contains(
        'if(playlist)t.video_playlist_episodes(count:episodeCount)',
      ),
      isTrue,
      reason: '播放列表副行用 i18n key video_playlist_episodes 显示集数，与单视频区分',
    );
    expect(
      src.contains('_buildPlaylistBadge('),
      isFalse,
      reason: '封面不再画播放列表角标（2026-10-25 定版：集数只进副行）',
    );
  });

  test('③ 长按菜单含「重命名」项 + 重命名落库刷新', () {
    final String src = read(
      'lib/src/pages/implementations/home_video_page.dart',
    );
    expect(
      src.contains('t.video_rename'),
      isTrue,
      reason: '长按菜单需有重命名项（i18n key video_rename）',
    );
    expect(
      src.contains('Future<void> _renameVideo('),
      isTrue,
      reason: '需有 _renameVideo 重命名对话框',
    );
    expect(
      src.contains('widget.repo.updateTitle('),
      isTrue,
      reason: '重命名必须经 repo.updateTitle 落库',
    );
  });
}

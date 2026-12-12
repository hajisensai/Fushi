import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';

import '../../helpers/source_guard.dart' show compactCode;
import '../../pages/video_fushi_page_source_corpus.dart';

/// cehHSgF04K：「视频自动连播会取消沉浸模式；音量设置没有跟随系列」。
///
/// 两个症状同一根：统一合集 Phase 3 之后本地换集 = pushReplacement 一个新的单集页，
/// 每集是独立 VideoBooks 行。
///  * 沉浸锁定是页面局部状态（`_immersiveLocked`），换集时没交接，新页恒从未锁定开始；
///  * 音量键 `video_volume_<bookUid>` 随之变成「每集一个」，连播到下一集读的是那集自己的
///    值（多半是默认 100）。
///
/// ① 新页构造口真的把沉浸锁定透传下去（真实 widget 构造，不靠字符串）；② 接线守卫：
/// 换集交接当前锁定态、initState 在订阅前播种、页面读写音量带上合集 id（系列值优先、
/// 回退本集，语义钉在 fushi_engine 的 `video_playback_settings_store_test.dart`；F5b 起
/// 存 `video_collection_playback_settings` / `video_playback_settings`，不再是偏好键）。
void main() {
  group('沉浸锁定随换集交接', () {
    test('neutralized 入口把 initialImmersiveLocked 透传给新页', () {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);
      VideoFushiPage pageOf(bool locked) {
        final FushiAppUiScaleNeutralizer w =
            VideoFushiPage.neutralized(
                  bookUid: 'ep2',
                  repo: repo,
                  playlistCollectionId: 7,
                  initialImmersiveLocked: locked,
                )
                as FushiAppUiScaleNeutralizer;
        return w.child as VideoFushiPage;
      }

      expect(pageOf(true).initialImmersiveLocked, isTrue);
      expect(pageOf(false).initialImmersiveLocked, isFalse);
      expect(
        VideoFushiPage(bookUid: 'x', repo: repo).initialImmersiveLocked,
        isFalse,
        reason: '首开默认不锁',
      );
    });

    test('本地换集把当前锁定态交给新页；initState 在订阅前播种', () {
      final String episode = File(
        'lib/src/pages/implementations/video_fushi/episode.part.dart',
      ).readAsStringSync();
      expect(
        compactCode(episode),
        contains(
          compactCode('initialImmersiveLocked: _immersiveLocked.value,'),
        ),
        reason: '手动换集与自动连播都走 _switchEpisode 的同一个新页构造',
      );
      final String page = compactCode(readVideoFushiSource());
      final int seed = page.indexOf(
        compactCode('_immersiveLocked.value = widget.initialImmersiveLocked;'),
      );
      final int listen = page.indexOf(
        compactCode(
          '_immersiveLocked.addListener(_applyControlsVisibilityFromMediaKit);',
        ),
      );
      expect(seed, greaterThanOrEqualTo(0));
      expect(listen, greaterThan(seed), reason: '首帧控制条可见性就按锁定态派生');
    });
  });

  test('页面音量读写带上合集 id（系列级）', () {
    final String page = compactCode(readVideoFushiSource());
    for (final String call in <String>['volume(', 'setVolume(']) {
      expect(
        page,
        contains(
          compactCode(
            '_playbackSettings.$call videoUid: _activeBookUid, '
            'collectionId: widget.playlistCollectionId,',
          ),
        ),
      );
    }
  });
}

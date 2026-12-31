import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/dandanplay_client.dart';
import 'package:fushi/src/media/video/video_danmaku_controller.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';

class _InMemoryDanmakuSettings {
  bool enabled = true;
  bool onlineEnabled = true;
  int maxActive = 60;
  VideoDanmakuStyle style = VideoDanmakuStyle.defaults;
  String blockRulesText = '';
  final Map<String, int> episodeIds = <String, int>{};

  int styleWriteCount = 0;

  VideoDanmakuSettingsAdapter adapter() => VideoDanmakuSettingsAdapter(
    readEnabled: () => enabled,
    writeEnabled: (bool v) async => enabled = v,
    readOnlineEnabled: () => onlineEnabled,
    writeOnlineEnabled: (bool v) async => onlineEnabled = v,
    readMaxActive: () => maxActive,
    writeMaxActive: (int v) async => maxActive = v,
    readStyle: () => style,
    writeStyle: (VideoDanmakuStyle s) async {
      styleWriteCount++;
      style = s;
    },
    readBlockRulesText: () => blockRulesText,
    writeBlockRulesText: (String v) async => blockRulesText = v,
    readEpisodeId: (String uid) async => episodeIds[uid],
    writeEpisodeId: (String uid, int id) async => episodeIds[uid] = id,
  );
}

class _FakeDandanplayClient extends Fake implements DandanplayClient {
  _FakeDandanplayClient({
    this.onFetchByMatch,
    this.onFetchByKey,
    this.onSearch,
  });

  final Future<DandanplayFetchResult> Function(DandanplayMatch match)?
  onFetchByMatch;
  final Future<DandanplayFetchResult> Function(DandanplayFileKey key)?
  onFetchByKey;
  final Future<DandanplaySearchResult> Function(String keyword)? onSearch;

  bool closed = false;
  int matchCalls = 0;
  int keyCalls = 0;

  @override
  Future<DandanplayFetchResult> fetchCommentsForMatch(
    DandanplayMatch match, {
    bool withRelated = true,
  }) {
    matchCalls++;
    final Future<DandanplayFetchResult> Function(DandanplayMatch)? handler =
        onFetchByMatch;
    if (handler != null) return handler(match);
    return Future<DandanplayFetchResult>.value(
      const DandanplayFetchResult(status: DandanplayFetchStatus.noMatch),
    );
  }

  @override
  Future<DandanplayFetchResult> fetchBestDanmakuForKey(DandanplayFileKey key) {
    keyCalls++;
    final Future<DandanplayFetchResult> Function(DandanplayFileKey)? handler =
        onFetchByKey;
    if (handler != null) return handler(key);
    return Future<DandanplayFetchResult>.value(
      const DandanplayFetchResult(status: DandanplayFetchStatus.noMatch),
    );
  }

  @override
  Future<DandanplaySearchResult> searchEpisodes(String keyword) {
    final Future<DandanplaySearchResult> Function(String)? handler = onSearch;
    if (handler != null) return handler(keyword);
    return Future<DandanplaySearchResult>.value(
      const DandanplaySearchResult(
        status: DandanplayFetchStatus.hit,
        animes: <DandanplaySearchAnime>[],
      ),
    );
  }

  @override
  void close() {
    closed = true;
  }
}

/// 换集后才返回的一次手动绑定：结果，以及它有没有动到新集的画面。
typedef _LateBind = ({
  VideoDanmakuBindResult result,
  VideoDanmakuController controller,
  _InMemoryDanmakuSettings store,
  int notifications,
});

VideoDanmakuItem _item(String text, {int startMs = 1000}) => VideoDanmakuItem(
  text: text,
  startMs: startMs,
  mode: VideoDanmakuMode.scroll,
  colorArgb: 0xFFFFFFFF,
);

void main() {
  group('VideoDanmakuController', () {
    test('本地 sidecar 加载、屏蔽规则过滤与清空恢复', () async {
      final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings()
        ..blockRulesText = 'spoiler';
      final List<VideoDanmakuItem> raw = <VideoDanmakuItem>[
        _item('hello', startMs: 1000),
        _item('big spoiler alert', startMs: 2000),
        _item('world', startMs: 3000),
      ];
      final VideoDanmakuController controller = VideoDanmakuController(
        settings: store.adapter(),
        findSidecar: (_) async => '/videos/ep01.xml',
        loadSidecar: (File f) async =>
            VideoDanmakuLoadResult(items: raw, sourcePath: f.path),
      );
      addTearDown(controller.dispose);

      int notifications = 0;
      controller.addListener(() => notifications++);

      await controller.loadForVideo(
        videoPath: '/videos/ep01.mkv',
        episodeUid: 'ep-1',
      );
      expect(controller.items, hasLength(3));
      expect(
        controller.visibleItems.map((VideoDanmakuItem e) => e.text),
        <String>['hello', 'world'],
      );
      expect(notifications, greaterThan(0));

      // 清空屏蔽规则后，原始全集中的被屏蔽条立即重新可见。
      await controller.setBlockRules('');
      expect(controller.visibleItems, hasLength(3));
      expect(store.blockRulesText, '');

      // 关闭开关立刻清空原始与可见集。
      await controller.setEnabled(false);
      expect(controller.enabled, isFalse);
      expect(controller.items, isEmpty);
      expect(controller.visibleItems, isEmpty);
    });

    test('样式预览只改内存态、提交才规范化并落盘', () async {
      final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings();
      final VideoDanmakuController controller = VideoDanmakuController(
        settings: store.adapter(),
      );
      addTearDown(controller.dispose);

      int notifications = 0;
      controller.addListener(() => notifications++);

      controller.previewStyle(
        const VideoDanmakuStyle(fontScale: 1.5, opacity: 0.7),
      );
      expect(controller.style.fontScale, 1.5);
      expect(controller.style.opacity, 0.7);
      expect(store.styleWriteCount, 0);
      expect(notifications, 1);

      await controller.commitStyle(
        const VideoDanmakuStyle(fontScale: 1.4, opacity: 0.8),
      );
      expect(store.styleWriteCount, 1);
      expect(store.style.fontScale, 1.4);
      expect(controller.style.fontScale, 1.4);
      expect(notifications, 2);
    });

    test('写入落盘期间配置已整体换过：按当前生效值收尾，不把旧值盖回去', () async {
      final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings();
      final VideoDanmakuController controller = VideoDanmakuController(
        settings: store.adapter(),
      );
      addTearDown(controller.dispose);
      controller.replaceItems(<VideoDanmakuItem>[
        _item('first'),
        _item('second'),
      ]);

      // 内存桩同步落盘；await 之前改掉 store，就是「等待期间切了配置」。
      final Future<void> style = controller.commitStyle(
        const VideoDanmakuStyle(fontScale: 1.4),
      );
      store.style = const VideoDanmakuStyle(fontScale: 0.8);
      final Future<void> rules = controller.setBlockRules('first');
      store.blockRulesText = 'second';
      final Future<void> off = controller.setEnabled(false);
      store.enabled = true;
      await Future.wait(<Future<void>>[style, rules, off]);

      expect(controller.style.fontScale, 0.8);
      expect(
        controller.visibleItems.map((VideoDanmakuItem e) => e.text),
        <String>['first'],
      );

      // 没有变化不通知。
      int notifications = 0;
      controller.addListener(() => notifications++);
      controller
        ..syncStyle()
        ..syncBlockRules();
      expect(notifications, 0);
    });

    test('并发换集防竞态：慢返回的上一集不得覆盖新集弹幕', () async {
      final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings();
      final Completer<VideoDanmakuLoadResult> ep1Done =
          Completer<VideoDanmakuLoadResult>();
      final VideoDanmakuController controller = VideoDanmakuController(
        settings: store.adapter(),
        findSidecar: (String path) async => '$path.xml',
        loadSidecar: (File file) {
          if (file.path.contains('ep01')) return ep1Done.future;
          return Future<VideoDanmakuLoadResult>.value(
            VideoDanmakuLoadResult(
              items: <VideoDanmakuItem>[_item('ep02-comment')],
              sourcePath: file.path,
            ),
          );
        },
      );
      addTearDown(controller.dispose);

      final Future<void> firstLoad = controller.loadForVideo(
        videoPath: '/v/ep01.mkv',
        episodeUid: 'ep-1',
      );
      // 尚未返回就切到第 2 集。
      await controller.loadForVideo(
        videoPath: '/v/ep02.mkv',
        episodeUid: 'ep-2',
      );
      expect(
        controller.visibleItems.map((VideoDanmakuItem e) => e.text),
        <String>['ep02-comment'],
      );

      // 第 1 集迟到完成：必须被代次守卫丢弃，不能覆写第 2 集。
      ep1Done.complete(
        VideoDanmakuLoadResult(
          items: <VideoDanmakuItem>[_item('stale-ep01')],
          sourcePath: '/v/ep01.mkv.xml',
        ),
      );
      await firstLoad;
      expect(
        controller.visibleItems.map((VideoDanmakuItem e) => e.text),
        <String>['ep02-comment'],
      );
    });

    test('BUG-1057 在线缓存集失败不退回 16MiB 指纹重算；仅空命中才退回匹配', () async {
      final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings()
        ..episodeIds['ep-net'] = 101
        ..episodeIds['ep-empty'] = 202;
      int keyComputes = 0;
      final List<_FakeDandanplayClient> clients = <_FakeDandanplayClient>[];

      final VideoDanmakuController controller = VideoDanmakuController(
        settings: store.adapter(),
        findSidecar: (_) async => null,
        hasLocalSingleFile: (_) async => true,
        localFileKeyOf: (_) async {
          keyComputes++;
          return const DandanplayFileKey(
            fileName: 'ep.mkv',
            fileHash: 'abc',
            fileSize: 1024,
          );
        },
        clientFactory: () {
          final _FakeDandanplayClient client = _FakeDandanplayClient(
            onFetchByMatch: (DandanplayMatch m) async {
              if (m.episodeId == 101) {
                return const DandanplayFetchResult(
                  status: DandanplayFetchStatus.networkError,
                );
              }
              return const DandanplayFetchResult(
                status: DandanplayFetchStatus.hit,
                items: <VideoDanmakuItem>[],
              );
            },
            onFetchByKey: (_) async => DandanplayFetchResult(
              status: DandanplayFetchStatus.hit,
              match: const DandanplayMatch(episodeId: 303),
              items: <VideoDanmakuItem>[_item('matched-by-key')],
            ),
          );
          clients.add(client);
          return client;
        },
      );
      addTearDown(controller.dispose);

      // 网络失败：不得退回算指纹。
      await controller.loadForVideo(
        videoPath: '/v/ep-net.mkv',
        episodeUid: 'ep-net',
      );
      expect(keyComputes, 0);
      expect(controller.visibleItems, isEmpty);
      expect(clients.last.closed, isTrue);

      // 有效命中但 0 条：退回指纹匹配并更新记忆的 episodeId。
      await controller.loadForVideo(
        videoPath: '/v/ep-empty.mkv',
        episodeUid: 'ep-empty',
      );
      expect(keyComputes, 1);
      expect(store.episodeIds['ep-empty'], 303);
      expect(
        controller.visibleItems.map((VideoDanmakuItem e) => e.text),
        <String>['matched-by-key'],
      );
      expect(clients.every((_FakeDandanplayClient c) => c.closed), isTrue);
    });

    test('手动搜索与绑定：失败不落 episodeId；成功落盘、自动开开关并覆盖当前弹幕', () async {
      final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings()
        ..enabled = false;
      DandanplayFetchResult nextReply = const DandanplayFetchResult(
        status: DandanplayFetchStatus.networkError,
      );
      const DandanplaySearchEpisode ep = DandanplaySearchEpisode(
        episodeId: 777,
        episodeTitle: 'Ep 1',
      );
      final List<_FakeDandanplayClient> clients = <_FakeDandanplayClient>[];
      final VideoDanmakuController controller = VideoDanmakuController(
        settings: store.adapter(),
        clientFactory: () {
          final _FakeDandanplayClient c = _FakeDandanplayClient(
            onFetchByMatch: (_) async => nextReply,
            onSearch: (String keyword) async => DandanplaySearchResult(
              status: DandanplayFetchStatus.hit,
              animes: <DandanplaySearchAnime>[
                DandanplaySearchAnime(
                  animeId: 1,
                  animeTitle: keyword,
                  episodes: const <DandanplaySearchEpisode>[ep],
                ),
              ],
            ),
          );
          clients.add(c);
          return c;
        },
      );
      addTearDown(controller.dispose);

      // 0) 手动搜索并返回候选集，客户端用完即关。
      final DandanplaySearchResult searched = await controller.searchEpisodes(
        'Frieren',
      );
      expect(searched.status, DandanplayFetchStatus.hit);
      expect(searched.animes.single.animeTitle, 'Frieren');
      expect(clients.last.closed, isTrue);

      // 1) 网络错误：不落 episodeId，不强开弹幕。
      final VideoDanmakuBindResult failed = await controller.bindEpisode(
        ep,
        episodeUid: 'ep-1',
      );
      expect(failed.status, VideoDanmakuBindStatus.networkError);
      expect(store.episodeIds.containsKey('ep-1'), isFalse);
      expect(store.enabled, isFalse);

      // 2) 成功命中（含弹幕）：落 episodeId，自动开开关，更新可见集。
      nextReply = DandanplayFetchResult(
        status: DandanplayFetchStatus.hit,
        match: const DandanplayMatch(episodeId: 777),
        items: <VideoDanmakuItem>[_item('bound-comment')],
      );
      final VideoDanmakuBindResult ok = await controller.bindEpisode(
        ep,
        episodeUid: 'ep-1',
      );
      expect(ok.status, VideoDanmakuBindStatus.bound);
      expect(ok.commentCount, 1);
      expect(store.episodeIds['ep-1'], 777);
      expect(store.enabled, isTrue);
      expect(
        controller.visibleItems.map((VideoDanmakuItem e) => e.text),
        <String>['bound-comment'],
      );
    });

    group('手动绑定在途时换到别的集', () {
      const DandanplaySearchEpisode ep = DandanplaySearchEpisode(
        episodeId: 777,
        episodeTitle: 'Ep 1',
      );

      /// 第 2 集弹幕已在屏上时，让第 1 集的绑定请求以 [reply] 迟到返回。
      Future<_LateBind> bindAcrossSwitch(
        Future<DandanplayFetchResult> Function() reply, {
        bool enabled = true,
      }) async {
        final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings();
        final Completer<void> gate = Completer<void>();
        final VideoDanmakuController controller = VideoDanmakuController(
          settings: store.adapter(),
          findSidecar: (String path) async => '$path.xml',
          loadSidecar: (File f) async => VideoDanmakuLoadResult(
            items: <VideoDanmakuItem>[_item('ep02-comment')],
            sourcePath: f.path,
          ),
          clientFactory: () => _FakeDandanplayClient(
            onFetchByMatch: (_) async {
              await gate.future;
              return reply();
            },
          ),
        );
        addTearDown(controller.dispose);

        bool current = true;
        final Future<VideoDanmakuBindResult> bind = controller.bindEpisode(
          ep,
          episodeUid: 'ep-1',
          isCurrent: () => current,
        );
        current = false;
        await controller.loadForVideo(
          videoPath: '/v/ep02.mkv',
          episodeUid: 'ep-2',
        );
        store.enabled = enabled;
        int notifications = 0;
        controller.addListener(() => notifications++);
        gate.complete();
        final VideoDanmakuBindResult result = await bind;
        return (
          result: result,
          controller: controller,
          store: store,
          notifications: notifications,
        );
      }

      void expectScreenUntouched(
        VideoDanmakuController controller,
        int notifications,
      ) {
        expect(controller.items.map((VideoDanmakuItem e) => e.text), <String>[
          'ep02-comment',
        ]);
        expect(
          controller.visibleItems.map((VideoDanmakuItem e) => e.text),
          <String>['ep02-comment'],
        );
        expect(notifications, 0);
        expect(controller.debugActiveClientCount, 0);
      }

      Future<DandanplayFetchResult> hit() async => DandanplayFetchResult(
        status: DandanplayFetchStatus.hit,
        match: const DandanplayMatch(episodeId: 777),
        items: <VideoDanmakuItem>[_item('ep01-comment')],
      );

      test('命中：选择记到发起那一集，不画到新集上', () async {
        final _LateBind r = await bindAcrossSwitch(hit);
        expect(r.result.status, VideoDanmakuBindStatus.stale);
        expect(r.store.episodeIds, <String, int>{'ep-1': 777});
        expectScreenUntouched(r.controller, r.notifications);
      });

      test('命中但总开关已关：只记选择，不替新集打开总开关', () async {
        final _LateBind r = await bindAcrossSwitch(hit, enabled: false);
        expect(r.result.status, VideoDanmakuBindStatus.stale);
        expect(r.store.episodeIds, <String, int>{'ep-1': 777});
        expect(r.store.enabled, isFalse);
        expectScreenUntouched(r.controller, r.notifications);
      });

      test('拉取失败 / 抛异常：不落 episodeId，照实回传失败', () async {
        final _LateBind failed = await bindAcrossSwitch(
          () async => const DandanplayFetchResult(
            status: DandanplayFetchStatus.networkError,
          ),
        );
        expect(failed.result.status, VideoDanmakuBindStatus.networkError);
        expect(failed.store.episodeIds, isEmpty);
        expectScreenUntouched(failed.controller, failed.notifications);

        final _LateBind thrown = await bindAcrossSwitch(
          () async => throw const FormatException('bad payload'),
        );
        expect(thrown.result.status, VideoDanmakuBindStatus.exception);
        expect(thrown.store.episodeIds, isEmpty);
        expectScreenUntouched(thrown.controller, thrown.notifications);
      });
    });

    test('dispose 立刻关闭在途客户端并屏蔽后续迟到回调与通知', () async {
      final _InMemoryDanmakuSettings store = _InMemoryDanmakuSettings()
        ..episodeIds['ep-1'] = 888;
      final Completer<DandanplayFetchResult> pendingFetch =
          Completer<DandanplayFetchResult>();
      late _FakeDandanplayClient spawned;
      final VideoDanmakuController controller = VideoDanmakuController(
        settings: store.adapter(),
        findSidecar: (_) async => null,
        hasLocalSingleFile: (_) async => true,
        clientFactory: () {
          spawned = _FakeDandanplayClient(
            onFetchByMatch: (_) => pendingFetch.future,
          );
          return spawned;
        },
      );

      int notificationsAfterDispose = 0;
      controller.addListener(() {
        if (controller.isDisposed) notificationsAfterDispose++;
      });

      final Future<void> load = controller.loadForVideo(
        videoPath: '/v/ep01.mkv',
        episodeUid: 'ep-1',
      );
      // 等到客户端真正创建并进入 fetchCommentsForMatch。
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.debugActiveClientCount, 1);
      expect(spawned.closed, isFalse);

      controller.dispose();
      expect(controller.isDisposed, isTrue);
      expect(spawned.closed, isTrue);
      expect(controller.debugActiveClientCount, 0);

      // 迟到结果返回：不抛、不通知、不写回状态。
      pendingFetch.complete(
        DandanplayFetchResult(
          status: DandanplayFetchStatus.hit,
          match: const DandanplayMatch(episodeId: 888),
          items: <VideoDanmakuItem>[_item('late')],
        ),
      );
      await load;
      expect(notificationsAfterDispose, 0);
      expect(controller.items, isEmpty);
      expect(controller.visibleItems, isEmpty);
    });
  });
}

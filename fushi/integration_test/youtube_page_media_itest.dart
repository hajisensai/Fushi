// app 内 YouTube 制卡取页面已缓冲音画的真机取证（Windows 离屏 runner，真 WebView2 + 真 YouTube）：
//  ① app 内浏览器：弹窗制卡（fushiLookupMineContext）与手机遥控（fushiRemoteMineContext）；
//  ② 原生播放器页网页档：WebVideoSession.pageMediaClip。
// 每条都把拿到的素材用 app 自己的 ffmpeg 合成，断言两条轨都在、时长盖住那一句。
//
// 依赖网络，仅在 FUSHI_YOUTUBE_PAGE_MEDIA_ITEST=1 时跑；同时设 FUSHI_TEST_MUTE_AUDIO=1 让网页全程静音。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/mining/page_media_clip.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/fushi_web_browser_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart'
    show openLocalVideoBook;
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show VideoFushiPage, VideoFushiTestHooks;
import 'package:fushi/src/web_browser/features/extension_host/web_browser_extension_host_feature.dart';
import 'package:fushi/src/web_browser/tabs/web_browser_tab.dart';

import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _videoId = 'dQw4w9WgXcQ';
const String _url = 'https://www.youtube.com/watch?v=$_videoId';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('app 内 YouTube 制卡取得到页面已缓冲的音画', (WidgetTester tester) async {
    if (Platform.environment['FUSHI_YOUTUBE_PAGE_MEDIA_ITEST'] != '1') return;
    final FlutterExceptionHandler? errorHandler = FlutterError.onError;
    addTearDown(() => FlutterError.onError = errorHandler);
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue);
    await tester.pump(const Duration(seconds: 2));
    final AppModel appModel = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp).first),
    ).read(appProvider);

    Future<T?> settle<T>(Future<T?> future, {int seconds = 15}) async {
      T? value;
      bool done = false;
      unawaited(
        future.then<void>(
          (T? v) {
            value = v;
            done = true;
          },
          onError: (Object e) {
            debugPrint('[page-media-itest] $e');
            done = true;
          },
        ),
      );
      for (int i = 0; i < seconds * 10 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return value;
    }

    Future<bool> waitFor(
      Future<bool> Function() cond, {
      int seconds = 60,
    }) async {
      final DateTime end = DateTime.now().add(Duration(seconds: seconds));
      while (DateTime.now().isBefore(end)) {
        if (await cond()) return true;
        await tester.pump(const Duration(milliseconds: 500));
      }
      return false;
    }

    // 每条路都跑完再一起判，一次就看得到全部结果。
    final List<String> failures = <String>[];
    Future<void> check(String label, PageMediaClip? clip) async {
      if (clip == null) {
        debugPrint('[page-media-itest] $label 没取到');
        failures.add('$label：应取到页面已缓冲的音画');
        return;
      }
      final PageClipFile? file = await settle(
        muxPageMediaClip(
          clip,
          tempDir: Directory.systemTemp.path,
          onFailure: (String r) => debugPrint('[page-media-itest] mux $r'),
        ),
        seconds: 30,
      );
      debugPrint(
        '[page-media-itest] $label audio=${clip.audio.length} '
        'video=${clip.video.length} start=${clip.mediaStartMs} '
        'mux=${file != null}',
      );
      if (file == null) {
        failures.add('$label：素材应能合成');
      } else {
        await file.delete();
      }
    }

    // ① app 内浏览器
    unawaited(
      openFushiWebBrowser(
        tester.element(find.byType(HomePage)),
        Uri.parse(_url),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final FushiWebBrowserPageState page = tester.state(
      find.byType(FushiWebBrowserPage, skipOffstage: false),
    );
    WebBrowserTab tab() => page.tabsController.activeTab!;
    final WebBrowserExtensionHostFeature host = page.features
        .whereType<WebBrowserExtensionHostFeature>()
        .single;
    // 广告期间留存脚本不给素材（免得录进卡里）：能跳就跳，正片放过 6 秒才算起播。
    const String play =
        '(function(){var p=document.querySelector("#movie_player");'
        'var v=p&&p.querySelector("video");if(!v)return 0;v.muted=true;'
        'if(v.paused)v.play();if(p.classList.contains("ad-showing")){'
        'var s=p.querySelector(".ytp-skip-ad-button,.ytp-ad-skip-button-modern");'
        'if(s)s.click();return 0;}return v.currentTime;})()';
    expect(
      await waitFor(() async {
        final Object? t = await settle<Object>(
          tab().controller
                  ?.evaluateJavascript(source: play)
                  .then((dynamic v) => v as Object?) ??
              Future<Object?>.value(),
        );
        return t is num && t > 6;
      }, seconds: 150),
      isTrue,
      reason: 'app 内浏览器里视频应起播',
    );
    final Object? remote = await settle(
      host.request(tab(), <String, Object?>{
        'type': 'fushiRemoteMineContext',
        'clipStartMs': 2000,
        'clipEndMs': 4500,
      }),
    );
    // 失败时要能看出卡在哪一步：留存脚本装没装、页面认的视频、缓冲区间、直接问留存脚本的回答。
    await settle<Object>(
      tab().controller!
          .evaluateJavascript(
            source:
                'window.__pm="pending";addEventListener("message",function(e){'
                'var d=e.data;if(d&&d.__fushiYoutubeMedia==="response"&&d.id==="diag")'
                'window.__pm=d.clips.length;});'
                'postMessage({__fushiYoutubeMedia:"request",id:"diag",videoId:"$_videoId",'
                'windows:[{key:"k",startMs:2000,endMs:4500}]},location.origin);1',
          )
          .then((dynamic v) => v as Object?),
    );
    await tester.pump(const Duration(seconds: 1));
    final Object? diag = await settle<Object>(
      tab().controller!
          .evaluateJavascript(
            source:
                '(function(){var v=document.querySelector("#movie_player video");'
                'var p=document.querySelector("#movie_player");var b=[];'
                'for(var i=0;i<v.buffered.length;i++)b.push([v.buffered.start(i),v.buffered.end(i)]);'
                'return JSON.stringify({url:location.href,tap:!!window.__fushiYoutubeMediaTap,'
                'host:!!window.__fushiExtHost,t:v.currentTime,b:b,src:String(v.currentSrc),'
                'obj:String(v.srcObject),ad:p.classList.contains("ad-showing"),'
                'id:p.getVideoData&&p.getVideoData().video_id,direct:window.__pm,'
                'append:String(SourceBuffer.prototype.appendBuffer).slice(0,60)});})()',
          )
          .then((dynamic v) => v as Object?),
    );
    debugPrint('[page-media-itest] diag=$diag');
    debugPrint(
      '[page-media-itest] remote='
      '${remote is Map ? <Object?, Object?>{for (final MapEntry<Object?, Object?> e in remote.entries) e.key: e.key == 'pageClip' ? '…' : e.value} : remote}',
    );
    await check(
      '手机遥控',
      remote is Map ? PageMediaClip.fromJson(remote['pageClip']) : null,
    );
    await settle(
      host.request(tab(), <String, Object?>{
        'type': 'fushiSubtitleSidePanelInstallTrack',
        'filename': 'itest.srt',
        'cues': <Object?>[
          for (int i = 0; i < 40; i++)
            <String, Object?>{
              'startMs': i * 5000,
              'endMs': i * 5000 + 4800,
              'text': '例文$i',
            },
        ],
      }),
    );
    // 5 秒一句：取的是正在放的那一句。
    ImmersionMinePayload? payload;
    await waitFor(() async {
      payload = await settle(
        host.lookupMinePayload(
          tab(),
          <String, String>{'expression': '例文'},
          documentTitle: 'T',
          sourceUrl: _url,
        ),
      );
      return payload?.pageClip != null;
    }, seconds: 40);
    debugPrint(
      '[page-media-itest] lookup id=${payload?.youtubeVideoId} '
      'window=${payload?.clipStartMs}-${payload?.clipEndMs}',
    );
    await check('弹窗制卡', payload?.pageClip);
    Navigator.of(page.context).pop();
    await tester.pump(const Duration(seconds: 1));

    // ② 原生播放器页网页档
    final VideoBookRepository repo = VideoBookRepository(appModel.database);
    final String uid = streamVideoBookUid(_url);
    await repo.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(uid),
        title: const Value<String>('page media itest'),
        videoPath: Value(rootRegistry.toStored(_url)),
      ),
    );
    unawaited(
      openLocalVideoBook(
        context: tester.element(find.byType(HomePage)),
        repo: repo,
        bookUid: uid,
      ),
    );
    VideoFushiTestHooks? hooks() {
      final Finder f = find.byType(VideoFushiPage);
      return f.evaluate().isEmpty
          ? null
          : tester.state<State<VideoFushiPage>>(f) as VideoFushiTestHooks;
    }

    expect(
      await waitFor(() async => (hooks()?.debugPositionMs ?? 0) > 6000),
      isTrue,
      reason: '网页档视频应起播',
    );
    await check(
      '网页视频页',
      await settle(hooks()!.debugWebPageMediaClip(2000, 4500)),
    );
    expect(failures, isEmpty);
  });
}

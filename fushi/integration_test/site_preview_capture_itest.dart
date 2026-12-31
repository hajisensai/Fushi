// 官网 fushi.moe 首页的「App 全貌」截图与「实机录屏」由这一份测试驱动真 app 产出。
//
// 不是回归测试：它把每个版本的真界面拍下来交给官网。入口是
// tool/site_previews/record_site_previews.ps1（准备夹具、置顶停靠、跑 runner、
// 后期缩放 / 混音 / 拷进官网仓），一般不直接跑本文件。
//
// 输入全部经 --dart-define：
//   SITE_PREVIEW_OUT      原始产物目录（overview-<id>.png = M3E、overview-apple-<id>.png = Apple，
//                         <场景>.mp4 与 <场景>.timeline.json）
//   SITE_PREVIEW_DEMO     官网 demo 夹具目录（tool/site_previews/extract_demo_fixtures.dart）
//   SITE_PREVIEW_LIBRARY  公有领域库素材目录（tool/site_previews/fetch_library_fixtures.dart）
//   SITE_PREVIEW_ONLY     逗号分隔的场景名（overview,video,manga,gal,audiobook,selftest），空 = 除 selftest 外全部
//
// 场景里的「点击」都走与真实输入同一条查词 / 制卡链路（视频 debugLookupAt、阅读器与
// 漫画在 WebView 里派发真点击、制卡点弹窗里真的 + 按钮），指针是 SitePreviewCursor
// 画上去的（用户 2026-10-27 拍板：录制时不动真鼠标）。制卡打到测试内的假 AnkiConnect。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebView;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/asr_host/asr_host.dart'
    show isAsrSupported, openAsrModelStore, saveAsrModelCatalog;
import 'package:fushi/src/asr_host/asr_model_catalog.dart' show AsrModelCatalog;
import 'package:fushi/src/lookup/sentence_extraction.dart'
    show lookupQueryFromIndex;
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/identity/pending_identity_widgets.dart'
    show PendingIdentityBanner;
import 'package:fushi/src/media/audiobook/tts/tts_services.dart'
    show TtsServices;
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart'
    show registerMangaAudio;
import 'package:fushi/src/media/manga/audio/manga_audio_playback_driver.dart'
    show MangaAudioPlaybackDriver;
import 'package:fushi/src/media/manga/audio/manga_audio_review_page.dart'
    show MangaAudioReviewPage;
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart'
    show mangaAudioScriptStoreFor, mangaRenderManifestFile;
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_page.dart'
    show MangaAudioWorkbenchPage;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi/src/media/import/pasted_text_book_dialog.dart';
import 'package:fushi/src/media/links/media_link_entries.dart';
import 'package:fushi/src/media/links/media_link_opener.dart';
import 'package:fushi/src/media/links/work_network_viewport.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/server/music_server_play_item.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerSearchResult, MusicServerTrack;
import 'package:fushi_engine/media/music/youtube/youtube_music_client.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show singleVideoBookUid;
import 'package:fushi/src/media/video/video_library_section.dart'
    show VideoLibrarySection;
import 'package:fushi/src/pages/implementations/library_layout/library_layout.dart'
    show LibraryLayout;
import 'package:fushi/src/media/video/subtitle/video_subtitle_studio_page.dart'
    show VideoSubtitleStudioPage;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart'
    show DictionaryPopupLayer;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show DictionaryPopupWebView, DictionaryPopupWebViewState;
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/pages/implementations/home_page.dart'
    show HomePage, homeActiveTabs;
import 'package:fushi/src/pages/implementations/home_widget_grid.dart'
    show homeWidgetEditRequested;
import 'package:fushi/src/pages/implementations/music/music_lyrics_page.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart'
    show HomeVideoPage;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/pages/implementations/srs/srs_rating_guide.dart'
    show srsRatingGuideVisibleProvider;
import 'package:fushi/src/sync/desktop_lookup_service.dart'
    show DesktopLookupService;
import 'package:fushi/src/pages/implementations/srs_statistics_page.dart'
    show SrsStatisticsTab;
import 'package:fushi/src/pages/implementations/stat_shared.dart'
    show StatCenterTabScope;
import 'package:fushi/src/pages/implementations/statistics_center_page.dart'
    show StatsCenterTab;
import 'package:fushi/src/pages/shared/library_section_tabs.dart'
    show LibrarySectionTabs;
import 'package:fushi/src/srs/srs_providers.dart'
    show
        miningDestinationProvider,
        srsChangeFeedScopeOverrides,
        srsEngineProvider,
        srsRevisionProvider,
        srsStoreChangeFeedProvider,
        srsStoreProvider;
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart'
    show SrsReviewPage;
import 'package:fushi_engine/srs/srs_mining_target.dart' show SrsMiningTarget;
import 'package:fushi/src/pages/implementations/work_network_page.dart';
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show VideoFushiPage, VideoFushiTestHooks;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout;
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/pages/implementations/subtitle_file_name_text.dart'
    show SubtitleFileNameText;
import 'package:fushi/src/pages/implementations/subtitle_search_panel.dart'
    show SubtitleSearchPanel;
import 'package:fushi/src/pages/implementations/subtitle_version_group_list.dart'
    show SubtitleVersionGroupList;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show kFushiToolbarOverflowKey;
import 'package:fushi/src/utils/components/fushi_icon_button.dart'
    show FushiIconButton;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiCard, FushiPageScaffold;
import 'package:fushi/src/utils/components/library_section_tab.dart'
    show LibrarySectionTab;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show AsrAudioProfile, AsrLanguage, AsrModelStore;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/srs/srs_db_store.dart' show SrsDbStore;
import 'package:fushi_engine/srs/srs_lookup_events.dart' show SrsLookupSource;
import 'package:fushi_engine/media/manga/mokuro_payload.dart'
    show MokuroPayload, parseMangaJson;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart'
    show VideoSubtitleSegmenterMode;
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_calibration.dart'
    show
        SrsCalibrationBin,
        SrsCalibrationData,
        SrsCalibrationPhase,
        SrsCalibrationProgress,
        SrsCalibrationReport,
        SrsCalibrationSeries,
        SrsUmPlus,
        SrsUmPlusBin;
import 'package:fushi_engine/srs/srs_storage.dart' show SrsStorage;
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart'
    show MangaRenderManifest, MangaRenderedLine;
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart'
    show CastLineKind, CastVoiceAssignment, MangaAudioScript, MangaScriptLine;
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart'
    show mangaPayloadOcrSignature;
import 'package:fushi_engine/tts/render/tts_cast.dart' show TtsCastCharacter;
import 'package:fushi_engine/tts/tts_voice_preset.dart'
    show TtsVoicePreset, TtsVoiceSelection;
import 'package:fushi_srs/fushi_srs.dart'
    show SrsSourceKind, SrsSourceRef, SrsTrustedClock;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/srs/srs_card_autoplay.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart';
import 'support/fake_ankiconnect.dart';
import 'support/fake_ankiconnect_setup.dart';
import 'support/site_preview_library_seed.dart';
import 'support/site_preview_recorder.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

part 'site_preview_update_video_scenes.dart';
part 'site_preview_uv_more.dart';
part 'site_preview_uv_voiced.dart';

const String _kOut = String.fromEnvironment('SITE_PREVIEW_OUT');
const String _kDemo = String.fromEnvironment('SITE_PREVIEW_DEMO');
const String _kLibrary = String.fromEnvironment('SITE_PREVIEW_LIBRARY');
const String _kOnly = String.fromEnvironment('SITE_PREVIEW_ONLY');

/// 更新视频的素材夹具目录（可空；布局同 demo：manga/、video/、dict/ + uv.json）。
const String _kUv = String.fromEnvironment('SITE_PREVIEW_UV');

/// 录屏场景的窗口客户区（逻辑像素）；官网成片就是这个比例。
const Size _kSceneSize = Size(1280, 720);

/// 漫画场景的客户区：单张竖版页（约 0.7 宽高比）加顶上一点余量，不留大黑边。
const Size _kMangaSceneSize = Size(760, 1000);

/// 「App 全貌」截图的客户区（逻辑像素），与官网 <img width/height> 一致。
const Size _kOverviewSize = Size(1440, 900);

bool _wants(String scene) {
  if (_kOnly.isEmpty) return scene != 'selftest';
  return _kOnly.split(',').map((String s) => s.trim()).contains(scene);
}

// ───────────────────────────── 窗口 / 抓图 ─────────────────────────────

/// 把客户区调成 [logical]。setSize 设的是外框，客户区更小，按实测差补一次。
Future<RecordingWindow> _resizeClient(WidgetTester tester, Size logical) async {
  Size target = logical;
  for (int attempt = 0; attempt < 3; attempt++) {
    await windowManager.setSize(target);
    await tester.pump(const Duration(milliseconds: 900));
    final double dpr = tester.view.devicePixelRatio;
    final Size client = tester.view.physicalSize / dpr;
    final Size delta = Size(
      logical.width - client.width,
      logical.height - client.height,
    );
    debugPrint(
      '[site-preview] resize try=$attempt target=$target client=$client',
    );
    if (delta.width.abs() < 1 && delta.height.abs() < 1) break;
    target = Size(target.width + delta.width, target.height + delta.height);
  }
  await tester.pump(const Duration(milliseconds: 600));
  final RecordingWindow? window = findOwnMainWindow();
  debugPrint('[site-preview] window=$window');
  expect(window, isNotNull, reason: '找不到本进程的主窗口');
  return window!;
}

/// 根 RenderView 抓一帧写 PNG。
///
/// WebView（查词结果等）的原生像素不在 Flutter 图层里，`toImage` 那块是空的：屏上可见的
/// [DictionaryPopupWebView] 另经它自己的抓图钩子（CDP 截图，离屏可用）取像素，贴回原位。
Future<void> _saveFrame(WidgetTester tester, File out) async {
  final RenderView view = tester.binding.renderViews.first;
  final OffsetLayer layer = view.debugLayer! as OffsetLayer;
  // 离屏窗口多半是 1x：按至少 2x 栅格化，后期缩回 1440×900 时文字边缘更干净。
  final double dpr = tester.view.devicePixelRatio < 2
      ? 2
      : tester.view.devicePixelRatio;
  ui.Image image = await layer.toImage(view.paintBounds, pixelRatio: dpr);
  final List<(Rect, ui.Image)> patches = await _visibleWebViewPixels(
    tester,
    view.paintBounds,
  );
  try {
    if (patches.isNotEmpty) {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas canvas = Canvas(recorder)
        ..drawImage(image, Offset.zero, Paint());
      for (final (Rect rect, ui.Image px) in patches) {
        canvas.drawImageRect(
          px,
          Offset.zero & Size(px.width.toDouble(), px.height.toDouble()),
          Rect.fromLTRB(
            rect.left * dpr,
            rect.top * dpr,
            rect.right * dpr,
            rect.bottom * dpr,
          ),
          Paint()..filterQuality = FilterQuality.high,
        );
      }
      final ui.Picture picture = recorder.endRecording();
      final ui.Image composed = await picture.toImage(
        image.width,
        image.height,
      );
      picture.dispose();
      image.dispose();
      image = composed;
    }
    final ByteData png = (await image.toByteData(
      format: ui.ImageByteFormat.png,
    ))!;
    await out.writeAsBytes(png.buffer.asUint8List(), flush: true);
    debugPrint(
      '[site-preview] saved ${out.path} ${image.width}x${image.height}'
      ' webviews=${patches.length}',
    );
  } finally {
    image.dispose();
    for (final (Rect _, ui.Image px) in patches) {
      px.dispose();
    }
  }
}

/// 屏上可见的查词 WebView 各自的全局矩形与原生截图。停驻的热槽 / realm 挪在屏外
/// （见 `parkedPopupLayer`），按与视口的重叠面积滤掉。
Future<List<(Rect, ui.Image)>> _visibleWebViewPixels(
  WidgetTester tester,
  Rect viewport,
) async {
  final List<(Rect, ui.Image)> out = <(Rect, ui.Image)>[];
  for (final Element e in find.byType(DictionaryPopupWebView).evaluate()) {
    final DictionaryPopupWebViewState state =
        (e as StatefulElement).state as DictionaryPopupWebViewState;
    final RenderObject? ro = state.context.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) continue;
    final Rect rect = _globalRect(ro, Offset.zero & ro.size);
    final Rect visible = rect.intersect(viewport);
    if (visible.isEmpty ||
        visible.width * visible.height < rect.width * rect.height * 0.5) {
      continue;
    }
    final List<int>? bytes = await state.debugCaptureWebView();
    if (bytes == null || bytes.isEmpty) {
      debugPrint('[site-preview] webview at $rect: no screenshot');
      continue;
    }
    final ui.Codec codec = await ui.instantiateImageCodec(
      Uint8List.fromList(bytes),
    );
    final ui.FrameInfo frame = await codec.getNextFrame();
    codec.dispose();
    debugPrint(
      '[site-preview] webview at $rect: '
      '${frame.image.width}x${frame.image.height}',
    );
    out.add((rect, frame.image));
  }
  return out;
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 30),
  String what = '',
  String Function()? diagnose,
}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!done()) {
    if (sw.elapsed > timeout) {
      fail('等待超时：$what${diagnose == null ? '' : '\n${diagnose()}'}');
    }
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _hold(WidgetTester tester, Duration d) async {
  final Stopwatch sw = Stopwatch()..start();
  while (sw.elapsed < d) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

// ───────────────────────────── 定位 ─────────────────────────────

/// [box] 里的 [local] 在屏幕上的矩形。两个角都要换算：界面放大时只平移原点，
/// 框里的偏移和大小就没跟着放大，指针和弹窗会落到旁边的字上。
Rect _globalRect(RenderBox box, Rect local) => Rect.fromPoints(
  box.localToGlobal(local.topLeft),
  box.localToGlobal(local.bottomRight),
);

/// 文本 [needle] 里第 [index] 个字在屏幕上的矩形（全局逻辑坐标）。
///
/// 字幕这类可点字的文本常拆成逐词 / 逐字的多个段落排版，所以按树序把所有已排版段落
/// 的文字拼起来找 [needle]，再落回命中那个字所在的段落取字形框。
Rect? _paragraphCharRect(WidgetTester tester, String needle, int index) {
  final List<RenderParagraph> paragraphs = <RenderParagraph>[];
  void visit(RenderObject o) {
    if (o is RenderParagraph && o.attached && o.hasSize) paragraphs.add(o);
    o.visitChildren(visit);
  }

  tester.binding.renderViews.first.visitChildren(visit);
  final List<String> texts = <String>[
    for (final RenderParagraph r in paragraphs) r.text.toPlainText(),
  ];
  final int at = texts.join().lastIndexOf(needle);
  if (at < 0) return null;
  int offset = at + index;
  for (int i = 0; i < paragraphs.length; i++) {
    if (offset < texts[i].length) {
      final List<TextBox> boxes = paragraphs[i].getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 1),
      );
      if (boxes.isEmpty) return null;
      return _globalRect(paragraphs[i], boxes.first.toRect());
    }
    offset -= texts[i].length;
  }
  return null;
}

/// 查词弹窗里已有词条的那一个 WebView。
Future<DictionaryPopupWebViewState?> _waitPopupWithEntries(
  WidgetTester tester,
) async {
  for (int i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 200));
    for (final Element e
        in find
            .byType(DictionaryPopupWebView, skipOffstage: false)
            .evaluate()) {
      final DictionaryPopupWebViewState s =
          (e as StatefulElement).state as DictionaryPopupWebViewState;
      final Object? n = await s.debugEval(
        "(window.__fushiRoot||document).querySelectorAll('.entry').length",
      );
      if ((int.tryParse('$n') ?? 0) > 0) return s;
    }
  }
  return null;
}

/// 录制前先把同一个词查一遍再关掉：查词缓存与弹窗 WebView 热槽都热好，录进去的那次
/// 点击一按就出词条——冷启动时弹窗要先建 WebView、跑首查，画面上会先空白一会儿。
Future<void> _prewarmLookup(
  WidgetTester tester,
  String what,
  Future<void> Function() lookup, {
  Future<void> Function()? close,
}) async {
  final Stopwatch sw = Stopwatch()..start();
  await lookup();
  final DictionaryPopupWebViewState? popup = await _waitPopupWithEntries(
    tester,
  );
  expect(popup, isNotNull, reason: '$what 预热查词应出词条');
  debugPrint('[site-preview] $what prewarm lookup ${sw.elapsedMilliseconds}ms');
  await _hold(tester, const Duration(milliseconds: 600));
  if (close != null) {
    await close();
  } else {
    // 走弹窗右上角 × 的同一条关闭汇聚点（onPop(0) 清整栈）。Escape 在视频页上
    // 不稳定（实测一次没关掉，预热弹窗挂在成片开头）。
    for (final DictionaryPopupLayer layer
        in tester
            .widgetList<DictionaryPopupLayer>(
              find.byType(DictionaryPopupLayer, skipOffstage: false),
            )
            .toList()
            .reversed) {
      layer.onClose?.call();
    }
  }
  await _hold(tester, const Duration(milliseconds: 1200));
  debugPrint(
    '[site-preview] $what prewarm closed; layers='
    '${find.byType(DictionaryPopupLayer, skipOffstage: false).evaluate().length}',
  );
}

/// 录制中的那次查词：等词条出现，并把「点下 → 词条出现」这段等待记成剪辑点。
///
/// 所有者 2026-10-27：成片里弹窗要一点就出，可以剪辑——后期剪掉这段，画面上点下去
/// 下一帧就是词条（冷查时的空白卡 / 检索中 / 未找到这些过渡帧一并剪掉）。
Future<DictionaryPopupWebViewState?> _timedPopup(
  WidgetTester tester,
  String what,
  Stopwatch sinceClick,
  SitePreviewTimeline tl,
) async {
  final DictionaryPopupWebViewState? popup = await _waitPopupWithEntries(
    tester,
  );
  // DOM 里有词条不等于画完：后续词条还在往里排（实测游戏段剪辑点后仍有 0.4 秒
  // 在逐条长出来）。等内容高度与词条数连续稳定，再留一点淡入时间才接回画面。
  if (popup != null) {
    String last = '';
    int stable = 0;
    final Stopwatch settle = Stopwatch()..start();
    while (stable < 3 && settle.elapsed.inMilliseconds < 2500) {
      final String now =
          '${await popup.debugEval("(()=>{const r=window.__fushiRoot||document;"
          "const s=document.scrollingElement||document.documentElement;"
          "return r.querySelectorAll('.entry').length+':'+s.scrollHeight;})()")}';
      stable = now == last ? stable + 1 : 0;
      last = now;
      await _hold(tester, const Duration(milliseconds: 80));
    }
  }
  await _hold(tester, const Duration(milliseconds: 200));
  final int entriesAt = _sinceStart(tl.recording);
  final int clickAt = entriesAt - sinceClick.elapsedMilliseconds;
  tl.cut(clickAt + 120, entriesAt);
  debugPrint(
    '[site-preview] $what lookup->entries ${sinceClick.elapsedMilliseconds}ms '
    '(cut ${clickAt + 120}..$entriesAt)',
  );
  return popup;
}

/// 弹窗里第一个词条的「+」制卡钮中心（全局逻辑坐标）。
Future<Offset?> _mineButtonCenter(
  DictionaryPopupWebViewState popup, {
  int entryIndex = 0,
}) async {
  final Object? raw = await popup.debugEval('''JSON.stringify((() => {
    const b = (window.__fushiRoot||document).querySelectorAll('.entry .mine-button')[$entryIndex];
    if (!b) return null;
    const r = b.getBoundingClientRect();
    return {x: r.left + r.width / 2, y: r.top + r.height / 2};
  })())''');
  if (raw == null || '$raw' == 'null') return null;
  final Map<String, Object?> m = jsonDecode('$raw') as Map<String, Object?>;
  final RenderBox box = popup.context.findRenderObject()! as RenderBox;
  return box.localToGlobal(
    Offset((m['x']! as num).toDouble(), (m['y']! as num).toDouble()),
  );
}

/// 指针移到弹窗第 [entryIndex] 个词条的「+」并点下（真点 DOM 里的按钮），等假 AnkiConnect 收到卡。
Future<void> _mineFromPopup(
  WidgetTester tester,
  SitePreviewCursor cursor,
  DictionaryPopupWebViewState popup,
  FakeAnkiConnect anki, {
  int entryIndex = 0,
}) async {
  final int before = anki.notes.length;
  // 制卡目标是 Fushi 复习时卡不经 AnkiConnect：等复习库的修订号（写库后 +1）。
  final ProviderContainer container = ProviderScope.containerOf(popup.context);
  final bool toSrs = container
      .read(miningDestinationProvider)
      .landsInLocalReview;
  final int revisionBefore = container.read(srsRevisionProvider);
  final Offset? target = await _mineButtonCenter(popup, entryIndex: entryIndex);
  debugPrint('[site-preview] mine button target=$target');
  if (target != null) {
    await cursor.moveTo(tester, target);
    await cursor.click(
      tester,
      onDown: () async {
        await popup.debugEval(
          "(window.__fushiRoot||document).querySelectorAll('.entry .mine-button')[$entryIndex].click()",
        );
      },
    );
  } else {
    debugPrint('[site-preview] 弹窗里没有 .mine-button，直接走 mineEntryByIndex');
    await popup.mineEntryByIndex(entryIndex, releaseWhenPayloadConsumed: true);
  }
  await _waitFor(
    tester,
    () => toSrs
        ? container.read(srsRevisionProvider) > revisionBefore
        : anki.notes.length > before,
    timeout: const Duration(seconds: 40),
    what: toSrs ? '卡片写进 Fushi 复习库' : '假 AnkiConnect 收到 addNote',
    diagnose: () =>
        '假 AnkiConnect 收到的请求：'
        '${anki.requests.map((Map<String, Object?> r) => r['action']).join(', ')}\n'
        '媒体：${anki.mediaFileNames.join(', ')}',
  );
}

/// WebView（阅读器 / 漫画）视口里一个字的中心：返回 {x,y}（CSS px，视口坐标）。
String _textPointJs(String needle, int index) =>
    '''
JSON.stringify((() => {
  const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
  let n;
  while ((n = w.nextNode())) {
    const t = n.nodeValue || '';
    let i = t.indexOf(${jsonEncode(needle)});
    while (i >= 0) {
      const r = document.createRange();
      r.setStart(n, i + $index); r.setEnd(n, i + $index + 1);
      for (const b of r.getClientRects()) {
        if (b.width > 1 && b.height > 1 && b.right > 0 && b.bottom > 0 &&
            b.left < innerWidth && b.top < innerHeight) {
          return {x: (b.left + b.right) / 2, y: (b.top + b.bottom) / 2};
        }
      }
      i = t.indexOf(${jsonEncode(needle)}, i + 1);
    }
  }
  return null;
})())''';

String _dispatchClickJs(double x, double y) =>
    '''
(() => {
  const t = document.elementFromPoint($x, $y) || document.body;
  const init = {bubbles: true, cancelable: true, view: window, clientX: $x, clientY: $y, button: 0};
  t.dispatchEvent(new PointerEvent('pointerdown', Object.assign({pointerType: 'mouse', pointerId: 7, isPrimary: true, buttons: 1}, init)));
  t.dispatchEvent(new PointerEvent('pointerup', Object.assign({pointerType: 'mouse', pointerId: 7, isPrimary: true, buttons: 0}, init)));
  t.dispatchEvent(new MouseEvent('click', Object.assign({detail: 1}, init)));
  return 'ok';
})()''';

Offset _webViewToGlobal(
  WidgetTester tester,
  Finder webView,
  Map<String, Object?> pt,
) {
  final RenderBox box = tester.renderObject<RenderBox>(webView);
  return box.localToGlobal(
    Offset((pt['x']! as num).toDouble(), (pt['y']! as num).toDouble()),
  );
}

// ───────────────────────────── 夹具 ─────────────────────────────

Map<String, Object?> _demoJson() =>
    jsonDecode(File(p.join(_kDemo, 'demo.json')).readAsStringSync())
        as Map<String, Object?>;

String _demoPath(String rel) => p.normalize(p.join(_kDemo, rel));

Future<void> _importDemoDictionaries(AppModel appModel) async {
  final Directory dir = Directory(p.join(_kDemo, 'dict'));
  final List<File> zips =
      dir
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.zip'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  for (final File zip in zips) {
    final ValueNotifier<String> progress = ValueNotifier<String>('');
    try {
      await appModel.dictionaryMaintenance.importDictionary(
        file: zip,
        progressNotifier: progress,
        onImportSuccess: () {},
      );
    } finally {
      progress.dispose();
    }
  }
  debugPrint(
    '[site-preview] dictionaries=${appModel.dictRepo.dictionaries.length}'
    ' (zips=${zips.length})',
  );
}

Directory _scratch(String name) {
  const String testRoot = String.fromEnvironment('FUSHI_TEST_ROOT');
  final Directory d = Directory(
    p.join(
      testRoot.isEmpty ? Directory.systemTemp.path : testRoot,
      'site-preview',
      name,
    ),
  )..createSync(recursive: true);
  return d;
}

// ───────────────────────────── 场景 ─────────────────────────────

class _Ctx {
  _Ctx(this.tester, this.appModel, this.anki, this.out);

  final WidgetTester tester;
  final AppModel appModel;
  final FakeAnkiConnect anki;
  final Directory out;

  NavigatorState get nav => appModel.navigatorKey.currentState!;

  Future<(SitePreviewRecording, SitePreviewTimeline, SitePreviewCursor)> begin(
    String scene,
    RecordingWindow window,
    Offset cursorAt,
  ) async {
    final SitePreviewCursor cursor = SitePreviewCursor.attach(tester);
    cursor.show(cursorAt);
    await tester.pump(const Duration(milliseconds: 100));
    final SitePreviewRecording rec = await SitePreviewRecording.start(
      window: window,
      output: File(p.join(out.path, '$scene.mp4')),
    );
    return (rec, SitePreviewTimeline(rec), cursor);
  }

  Future<void> end(
    String scene,
    SitePreviewRecording rec,
    SitePreviewTimeline tl,
    SitePreviewCursor cursor, {
    required int posterMs,
    Size outSize = _kSceneSize,
  }) async {
    final int code = await rec.stop();
    cursor.dispose();
    expect(code, 0, reason: '$scene 录屏 ffmpeg 应正常收尾');
    tl.extra['posterMs'] = posterMs;
    tl.extra['trimStartMs'] = 300;
    tl.extra['outWidth'] = outSize.width.round();
    tl.extra['outHeight'] = outSize.height.round();
    await tl.write(File(p.join(out.path, '$scene.timeline.json')));
  }
}

int _sinceStart(SitePreviewRecording rec) =>
    DateTime.now().difference(rec.startedAt).inMilliseconds;

/// 视频：字幕上点「大好き」→ 弹窗 → + 制卡。
Future<void> _sceneVideo(_Ctx c) async {
  final Map<String, Object?> demo = _demoJson();
  final Map<String, Object?> preset =
      (demo['presetLookups']! as List<Object?>).first! as Map<String, Object?>;
  await _recordVideoLookup(
    c,
    scene: 'video',
    videoSrc: _demoPath('video/demo.mp4'),
    srtSrc: _demoPath('video/demo.srt'),
    sentence: preset['sentence']! as String,
    charIndex: preset['charIndex']! as int,
    length: preset['length']! as int,
    cueStart: preset['cueStartMs']! as int,
    title: (preset['miscInfo'] as String?) ?? 'Fushi demo',
    size: _kSceneSize,
  );
}

/// 播到 [sentence] 那句字幕后暂停，指针点第 [charIndex] 个字 → 弹窗 → + 制卡。
Future<void> _recordVideoLookup(
  _Ctx c, {
  required String scene,
  required String videoSrc,
  required String srtSrc,
  required String sentence,
  required int charIndex,
  required int length,
  required int cueStart,
  required String title,
  required Size size,
  int mineEntryIndex = 0,
  Duration tail = const Duration(milliseconds: 2400),
}) async {
  final WidgetTester tester = c.tester;
  // sidecar 字幕与视频同名同目录。
  final Directory dir = _scratch(scene);
  final File video = File(
    videoSrc,
  ).copySync(p.join(dir.path, 'clip${p.extension(videoSrc)}'));
  File(srtSrc).copySync(p.join(dir.path, 'clip.srt'));
  final VideoBookRepository repo = VideoBookRepository(c.appModel.database);
  final String uid = singleVideoBookUid(video.path);
  await repo.database.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value(uid),
      title: Value(title),
      videoPath: Value(rootRegistry.toStored(video.absolute.path)),
    ),
  );

  unawaited(
    c.nav.push(
      MaterialPageRoute<void>(
        builder: (_) => VideoFushiPage(bookUid: uid, repo: repo),
      ),
    ),
  );
  VideoFushiTestHooks hooks() =>
      tester.state<State<VideoFushiPage>>(find.byType(VideoFushiPage))
          as VideoFushiTestHooks;
  await _waitFor(
    tester,
    () =>
        find.byType(VideoFushiPage).evaluate().isNotEmpty &&
        hooks().debugPositionMs != null &&
        hooks().debugCueCount > 0,
    what: '视频页就绪',
  );
  final RecordingWindow window = await _resizeClient(tester, size);
  await hooks().debugPause();
  await _prewarmLookup(
    tester,
    scene,
    () => hooks().debugLookupAt(sentence, charIndex),
  );
  await hooks().debugPause();
  final int playFrom = (cueStart - 3200).clamp(0, 1 << 30);
  await hooks().debugSeekMs(playFrom);
  await _hold(tester, const Duration(milliseconds: 1500));

  final (
    SitePreviewRecording rec,
    SitePreviewTimeline tl,
    SitePreviewCursor cursor,
  ) = await c.begin(
    scene,
    window,
    Offset(size.width - 220, size.height - 160),
  );
  await _hold(tester, const Duration(milliseconds: 500));
  tl.playAudio(video.path, fromMs: playFrom);
  await hooks().debugPlay();
  // 播到目标句出现后再多播 1.6 秒才暂停，停下马上去点：停着不动的那一下像卡住。
  await _waitFor(
    tester,
    () => (hooks().debugPositionMs ?? 0) > cueStart + 1600,
    what: '播到目标字幕',
  );
  await hooks().debugPause();
  tl.stopAudio();

  final String word = sentence.substring(charIndex, charIndex + length);
  final Rect? wordRect = _paragraphCharRect(tester, word, 0);
  debugPrint('[site-preview] video word=$word rect=$wordRect');
  expect(wordRect, isNotNull, reason: '字幕上应能定位到「$word」');
  // 弹窗按被点字的真实字形框定位（钩子默认锚点是固定占位矩形）。
  final Rect anchor = _paragraphCharRect(tester, word, 0)!;
  await cursor.moveTo(tester, anchor.center);
  final Stopwatch clickAt = Stopwatch();
  await cursor.click(
    tester,
    onDown: () {
      clickAt.start();
      tl.markLookup(
        word,
        Offset(anchor.center.dx / size.width, anchor.center.dy / size.height),
      );
      return hooks().debugLookupAt(sentence, charIndex, anchor: anchor);
    },
  );
  final DictionaryPopupWebViewState? popup = await _timedPopup(
    tester,
    scene,
    clickAt,
    tl,
  );
  expect(popup, isNotNull, reason: '视频查词弹窗应出词条');
  final int posterMs = _sinceStart(rec) + 1200;
  await _hold(tester, const Duration(milliseconds: 2600));
  await _mineFromPopup(
    tester,
    cursor,
    popup!,
    c.anki,
    entryIndex: mineEntryIndex,
  );
  await _hold(tester, tail);
  await c.end(scene, rec, tl, cursor, posterMs: posterMs, outSize: size);
  c.nav.pop();
  await _hold(tester, const Duration(seconds: 1));
}

/// 阅读 + 有声书：朗读几句、句子高亮，点「わたしたち」→ 弹窗 → + 制卡。
/// 更新视频的 uv-audiobook 只要跟读（[lookup] 为 false）：念完五句就收，不停下来查词。
Future<void> _sceneAudiobook(
  _Ctx c, {
  String scene = 'audiobook',
  Size size = _kSceneSize,
  double? fontSize,
  bool lookup = true,
}) async {
  final WidgetTester tester = c.tester;
  final Map<String, Object?> book =
      _demoJson()['book']! as Map<String, Object?>;
  final List<Map<String, Object?>> cues = <Map<String, Object?>>[
    for (final Object? e
        in jsonDecode(
              File(_demoPath(book['cues']! as String)).readAsStringSync(),
            )
            as List<Object?>)
      e! as Map<String, Object?>,
  ];
  const String target = 'わたしたち';
  final int targetCue = cues.indexWhere(
    (Map<String, Object?> q) => (q['text']! as String).contains(target),
  );
  expect(targetCue, greaterThanOrEqualTo(0), reason: '正文应含「$target」');

  // 正文：两句一段，便于竖排翻页里成段落。
  final StringBuffer body = StringBuffer();
  for (int i = 0; i < cues.length; i += 2) {
    body.write('<p>');
    for (int j = i; j < cues.length && j < i + 2; j++) {
      body.write(const HtmlEscape().convert(cues[j]['text']! as String));
    }
    body.write('</p>');
  }
  final Uint8List epub = EpubBuilder.assemble(
    title: '安達としまむら',
    uidPrefix: 'site-preview-abook-',
    language: 'ja',
    chapterXhtmls: <String>[
      '<?xml version="1.0" encoding="utf-8"?>'
          '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja">'
          '<head><title>安達としまむら</title></head><body>$body</body></html>',
    ],
  );
  await showBooksTab(tester);
  final String bookKey = await EpubImporter.import(
    db: c.appModel.database,
    bytes: epub,
    fileName: 'site_preview_abook.epub',
  );
  final File audio = File(_demoPath(book['audio']! as String));
  int norm = 0;
  final List<AudioCue> audioCues = <AudioCue>[];
  for (int i = 0; i < cues.length; i++) {
    final String text = cues[i]['text']! as String;
    final int len = AudioTextNormalizer.normalize(text).length;
    audioCues.add(
      AudioCue()
        ..bookKey = bookKey
        ..chapterHref = 'chapter-1.xhtml'
        ..sentenceIndex = i
        ..textFragmentId = SubtitleRematchCodec.encodeHit(
          sectionIndex: 0,
          normCharStart: norm,
          normCharEnd: norm + len,
        )
        ..text = text
        ..startMs = cues[i]['startMs']! as int
        ..endMs = cues[i]['endMs']! as int
        ..audioFileIndex = 0,
    );
    norm += len;
  }
  final AudiobookRepository repo = AudiobookRepository(c.appModel.database);
  await repo.replaceAlignment(
    bookKey: bookKey,
    format: 'srt',
    path: rootRegistry.toStored(audio.path),
  );
  await repo.replaceAudio(bookKey: bookKey, audioPaths: <String>[audio.path]);
  await repo.saveCues(bookKey: bookKey, cues: audioCues);
  await repo.updateFollowAudio(bookKey: bookKey, value: true);
  await ReaderFushiSource.instance.setReaderWritingMode('vertical-rl');
  if (fontSize != null) {
    await ReaderFushiSource.instance.setReaderFontSize(fontSize);
    // 大字号的更新视频：上下各留一条边，字不顶到屏幕边框。
    await ReaderFushiSource.instance.setReaderMarginTop(8);
    await ReaderFushiSource.instance.setReaderMarginBottom(8);
  }

  await openBookViaProductionPath(tester, bookKey);
  await _waitFor(
    tester,
    () => find
        .byKey(const ValueKey<String>('fushi_content_ready'))
        .evaluate()
        .isNotEmpty,
    timeout: const Duration(seconds: 60),
    what: '阅读器正文就绪',
  );
  AudiobookPlayerController? ctrl() =>
      c.appModel.audiobookHost.audiobookSession.controller;
  await _waitFor(
    tester,
    () => (ctrl()?.chapterCueCount ?? 0) > 0,
    timeout: const Duration(seconds: 40),
    what: '有声书控制器挂上',
  );
  final RecordingWindow window = await _resizeClient(tester, size);
  await _hold(tester, const Duration(milliseconds: 1500));
  final Finder webView = find.byKey(const ValueKey<String>('fushi_webview'));
  final Future<dynamic> Function(String)? eval =
      ReaderFushiPage.debugEvaluateJavascript;
  Future<Map<String, Object?>> targetPoint() async {
    final Object? raw = await eval!(_textPointJs(target, 0));
    expect(raw, isNotNull, reason: '正文里应能定位到「$target」');
    return jsonDecode('$raw') as Map<String, Object?>;
  }

  Future<void> clickTarget(Map<String, Object?> pt) async => eval!(
    _dispatchClickJs(
      (pt['x']! as num).toDouble(),
      (pt['y']! as num).toDouble(),
    ),
  );
  if (lookup) {
    await _prewarmLookup(
      tester,
      scene,
      () async => clickTarget(await targetPoint()),
    );
  }
  await ctrl()!.pause();
  await ctrl()!.skipToCueIndex(0);
  await _hold(tester, const Duration(milliseconds: 1500));

  final (
    SitePreviewRecording rec,
    SitePreviewTimeline tl,
    SitePreviewCursor cursor,
  ) = await c.begin(
    scene,
    window,
    const Offset(1100, 600),
  );
  if (!lookup) cursor.hide();
  // 更新视频里屏幕要先飞进来停稳，再开口念。
  await _hold(tester, Duration(milliseconds: lookup ? 500 : 1500));
  tl.playAudio(audio.path, fromMs: cues.first['startMs']! as int);
  unawaited(ctrl()!.play());
  if (!lookup) {
    await _waitFor(
      tester,
      () => (ctrl()?.currentCueIdx ?? 0) >= 5,
      timeout: const Duration(seconds: 40),
      what: '念完五句',
    );
    await ctrl()!.pause();
    tl.stopAudio();
    await _hold(tester, const Duration(milliseconds: 500));
    await c.end(scene, rec, tl, cursor, posterMs: 3000, outSize: size);
    c.nav.pop();
    await _hold(tester, const Duration(seconds: 1));
    return;
  }
  await _waitFor(
    tester,
    () => (ctrl()?.currentCueIdx ?? 0) > targetCue,
    timeout: const Duration(seconds: 30),
    what: '朗读过目标句',
  );
  await _hold(tester, const Duration(milliseconds: 600));
  await ctrl()!.pause();
  tl.stopAudio();
  await _hold(tester, const Duration(milliseconds: 500));

  final Map<String, Object?> pt = await targetPoint();
  await cursor.moveTo(tester, _webViewToGlobal(tester, webView, pt));
  final Stopwatch clickAt = Stopwatch();
  await cursor.click(
    tester,
    onDown: () async {
      clickAt.start();
      await clickTarget(pt);
    },
  );
  final DictionaryPopupWebViewState? popup = await _timedPopup(
    tester,
    'audiobook',
    clickAt,
    tl,
  );
  expect(popup, isNotNull, reason: '阅读器查词弹窗应出词条');
  final int posterMs = _sinceStart(rec) + 1200;
  await _hold(tester, const Duration(milliseconds: 2600));
  await _mineFromPopup(tester, cursor, popup!, c.anki);
  await _hold(tester, const Duration(milliseconds: 2400));
  await c.end('audiobook', rec, tl, cursor, posterMs: posterMs);
  c.nav.pop();
  await _hold(tester, const Duration(seconds: 1));
}

/// 漫画：点 OCR 气泡里的「お正月」→ 弹窗 → + 制卡。
const String _kDemoMangaKey = 'site-preview-manga';

/// 官网 demo 漫画页（带 OCR 框）登记成书库里的一本书（bookKey site-preview-manga）。
Future<void> _seedDemoManga(
  _Ctx c, {
  String root = _kDemo,
  String bookKey = _kDemoMangaKey,
  String title = 'ドラえもん',
}) async {
  String demoPath(String rel) => p.normalize(p.join(root, rel));
  final Object? ocr = jsonDecode(
    File(demoPath('manga/ocr.json')).readAsStringSync(),
  );
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[
    for (final Object? e
        in (ocr is Map<String, Object?>
            ? ocr['pages']! as List<Object?>
            : ocr! as List<Object?>))
      e! as Map<String, Object?>,
  ];
  final Directory dir = _scratch(bookKey);
  final Directory images = Directory(p.join(dir.path, 'images'))..createSync();
  final List<Map<String, Object?>> payloadPages = <Map<String, Object?>>[];
  for (final Map<String, Object?> page in pages) {
    final String name = page['image']! as String;
    File(demoPath('manga/$name')).copySync(p.join(images.path, name));
    payloadPages.add(<String, Object?>{
      'url': name,
      'width': page['width'],
      'height': page['height'],
      'blocks': <Object?>[
        for (final Object? b in page['blocks']! as List<Object?>)
          () {
            final Map<String, Object?> block = b! as Map<String, Object?>;
            final List<Object?> box = block['box']! as List<Object?>;
            final List<String> lines = <String>[
              for (final Object? l in block['lines']! as List<Object?>) '$l',
            ];
            final bool vertical = block['vertical'] == true;
            final double extent =
                (vertical
                        ? (box[2]! as num) - (box[0]! as num)
                        : (box[3]! as num) - (box[1]! as num))
                    .toDouble();
            return <String, Object?>{
              'box': box,
              'vertical': vertical,
              'font_size': (extent / lines.length).round(),
              'z_index': 0,
              'lines': lines,
            };
          }(),
      ],
    });
  }
  File(
    p.join(dir.path, 'manga.json'),
  ).writeAsStringSync(jsonEncode(<String, Object?>{'pages': payloadPages}));
  await c.appModel.database.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: title,
      epubPath: 'manga.json',
      extractDir: rootRegistry.toStored(dir.path),
      chapterCount: payloadPages.length,
      chaptersJson: '[]',
      importedAt: DateTime.now().millisecondsSinceEpoch,
      format: const Value<String>('manga'),
    ),
  );
  final EpubBookRow book = (await c.appModel.database.getEpubBook(bookKey))!;
  await c.appModel.database.setMangaReaderOverride(book.uid, <String, Object?>{
    'mode': 'single',
    'autoMode': false,
    'direction': 'rtl',
    'ocrTrigger': 'manual',
  });
}

Future<void> _sceneManga(_Ctx c) async {
  final WidgetTester tester = c.tester;
  const String bookKey = _kDemoMangaKey;
  await _seedDemoManga(c);
  final BuildContext navContext = c.nav.context;
  unawaited(
    c.nav.push(
      adaptivePageRoute<void>(
        context: navContext,
        builder: (BuildContext context) => const FushiAppUiScaleNeutralizer(
          child: MangaFushiPage(item: null, bookKey: bookKey),
        ),
      ),
    ),
  );
  await _waitFor(
    tester,
    () => find
        .byKey(const ValueKey<String>('manga_content_ready'))
        .evaluate()
        .isNotEmpty,
    what: '漫画阅读页就绪',
  );
  // 竖版单页：窗口按页面比例开，16:9 会在页两侧留出大片黑边。
  final RecordingWindow window = await _resizeClient(tester, _kMangaSceneSize);
  await _hold(tester, const Duration(milliseconds: 2500));
  final dynamic reader = tester.state(find.byType(MangaFushiPage));
  final Finder webView = find.descendant(
    of: find.byType(MangaFushiPage),
    matching: find.byType(InAppWebView),
  );
  // 「お正月」在 .ocr-char 拼出的文字里的第一个字。
  Future<Map<String, Object?>> targetPoint() async {
    final Object? raw =
        await reader.debugEvaluateJavascript('''JSON.stringify((() => {
    const cs = Array.from(document.querySelectorAll('.ocr-char'));
    const s = cs.map(e => e.textContent).join('');
    const i = s.indexOf('お正月');
    if (i < 0) return null;
    const r = cs[i].getBoundingClientRect();
    return {x: r.left + r.width / 2, y: r.top + r.height / 2};
  })())''')
            as Object?;
    expect(raw, isNotNull, reason: 'OCR 字格里应能定位到「お正月」');
    return jsonDecode('$raw') as Map<String, Object?>;
  }

  Future<void> tapTarget(Map<String, Object?> pt) async =>
      reader.debugEvaluateJavascript(
        'window.__mangaBarrierTapAt(${pt['x']}, ${pt['y']})',
      );
  await _prewarmLookup(
    tester,
    'manga',
    () async => tapTarget(await targetPoint()),
  );

  final (
    SitePreviewRecording rec,
    SitePreviewTimeline tl,
    SitePreviewCursor cursor,
  ) = await c.begin(
    'manga',
    window,
    Offset(_kMangaSceneSize.width - 90, _kMangaSceneSize.height - 140),
  );
  await _hold(tester, const Duration(milliseconds: 900));
  final Map<String, Object?> pt = await targetPoint();
  await cursor.moveTo(
    tester,
    _webViewToGlobal(tester, webView.first, pt),
    duration: const Duration(milliseconds: 900),
  );
  final Stopwatch clickAt = Stopwatch();
  await cursor.click(
    tester,
    onDown: () async {
      clickAt.start();
      await tapTarget(pt);
    },
  );
  final DictionaryPopupWebViewState? popup = await _timedPopup(
    tester,
    'manga',
    clickAt,
    tl,
  );
  expect(popup, isNotNull, reason: '漫画查词弹窗应出词条');
  final int posterMs = _sinceStart(rec) + 1200;
  await _hold(tester, const Duration(milliseconds: 2600));
  await _mineFromPopup(tester, cursor, popup!, c.anki);
  await _hold(tester, const Duration(milliseconds: 2400));
  await c.end(
    'manga',
    rec,
    tl,
    cursor,
    posterMs: posterMs,
    outSize: _kMangaSceneSize,
  );
  c.nav.pop();
  await _hold(tester, const Duration(seconds: 1));
}

/// 游戏：替身游戏画面（官网 demo 截图 + 台词框）上点「意味不明」→ 标准查词弹窗 → + 制卡。
///
/// 真游戏里的卡片是贴在游戏窗口上的原生 WebView2 窗口，测试复现不了；所有者
/// 2026-10-27 说过游戏段「只需要换一下弹窗」——画面用 demo 截图，弹窗是真的。
Future<void> _sceneGal(_Ctx c) async {
  final WidgetTester tester = c.tester;
  final Map<String, Object?> gal = _demoJson()['gal']! as Map<String, Object?>;
  final Map<String, Object?> line =
      (gal['lineDetails']! as List<Object?>).first! as Map<String, Object?>;
  final String text = line['text']! as String;
  final Map<String, Object?> geo =
      gal['textCellGeometryPercent']! as Map<String, Object?>;
  const String word = '意味不明';
  final int index = text.indexOf(word);
  final SrsCardLookupController lookup = SrsCardLookupController();
  unawaited(
    c.nav.push(
      PageRouteBuilder<void>(
        pageBuilder: (_, __, ___) => _StandInGamePage(
          background: File(_demoPath(gal['background']! as String)),
          controller: lookup,
        ),
        transitionDuration: Duration.zero,
      ),
    ),
  );
  final RecordingWindow window = await _resizeClient(tester, _kSceneSize);
  await _hold(tester, const Duration(milliseconds: 1500));
  // 字格几何按替身页自己的尺寸算，再换成全局坐标：页面在 app 自绘标题栏下方，
  // 不是从窗口左上开始。
  final RenderBox pageBox = tester.renderObject<RenderBox>(
    find.byType(_StandInGamePage),
  );
  final Rect charRect = _globalRect(
    pageBox,
    _StandInGamePage.charRect(geo, index, pageBox.size),
  );
  debugPrint('[site-preview] gal char rect=$charRect page=${pageBox.size}');
  void lookupWord() => lookup.lookup(
    SrsCardLookupRequest(
      term: lookupQueryFromIndex(text, index),
      anchor: charRect,
      sentence: text,
    ),
  );
  // 卡面查词宿主的弹窗热槽要两轮才热透（实测只预热一轮时，录制中那次仍先空白、
  // 再出「检索中」、最后才出词条）。
  for (int round = 0; round < 2; round++) {
    await _prewarmLookup(
      tester,
      'gal#$round',
      () async => lookupWord(),
      close: () async => lookup.closeTop(),
    );
  }

  final (
    SitePreviewRecording rec,
    SitePreviewTimeline tl,
    SitePreviewCursor cursor,
  ) = await c.begin(
    'gal',
    window,
    const Offset(1050, 300),
  );
  await _hold(tester, const Duration(milliseconds: 600));
  tl.playAudio(_demoPath(line['voice']! as String));
  // 等这句语音念完一大半再点词。
  await _hold(tester, const Duration(milliseconds: 2600));
  await cursor.moveTo(tester, charRect.center);
  final Stopwatch clickAt = Stopwatch();
  await cursor.click(
    tester,
    onDown: () async {
      clickAt.start();
      lookupWord();
    },
  );
  final DictionaryPopupWebViewState? popup = await _timedPopup(
    tester,
    'gal',
    clickAt,
    tl,
  );
  expect(popup, isNotNull, reason: '游戏查词弹窗应出词条');
  final int posterMs = _sinceStart(rec) + 1200;
  await _hold(tester, const Duration(milliseconds: 2600));
  await _mineFromPopup(tester, cursor, popup!, c.anki);
  await _hold(tester, const Duration(milliseconds: 2400));
  await c.end('gal', rec, tl, cursor, posterMs: posterMs);
  lookup.closeAll();
  c.nav.pop();
  await _hold(tester, const Duration(seconds: 1));
}

/// 替身游戏画面：demo 截图铺满窗口。截图里本来就印着台词（官网 demo 也是在它上面
/// 叠可点字格），所以这里不再画字，只按同一套百分比字格几何算被点字的位置。
class _StandInGamePage extends StatelessWidget {
  const _StandInGamePage({required this.background, required this.controller});

  final File background;
  final SrsCardLookupController controller;

  static double _g(Map<String, Object?> geo, String k) =>
      (geo[k]! as num).toDouble();

  /// 第 [i] 个字格（以 1280×720 画面为准的百分比几何）。
  static Rect charRect(Map<String, Object?> geo, int i, Size size) {
    final double left =
        (_g(geo, 'firstCharLeft') + i * _g(geo, 'charPitch')) / 100;
    final double pitch = _g(geo, 'charPitch') / 100;
    final double top = _g(geo, 'top') / 100;
    final double h = _g(geo, 'height') / 100;
    return Rect.fromLTWH(
      left * size.width,
      top * size.height,
      pitch * size.width,
      h * size.height,
    );
  }

  @override
  Widget build(BuildContext context) {
    return SrsCardLookupHost(
      controller: controller,
      // 替身游戏画面上的点词：与真游戏查词同一来源。
      lookupEventSource: SrsLookupSource.galgame,
      child: ColoredBox(
        color: Colors.black,
        child: SizedBox.expand(child: Image.file(background, fit: BoxFit.fill)),
      ),
    );
  }
}

/// 「App 全貌」截图的文件名 id：官网按它找图（public/overview/<id>.jpg）。
///
/// 页面集合不在这里列：取 app 当前主导航（[homeActiveTabs]，与侧栏 / 底栏同一份），
/// 新加的主模块自动进官网截图；这里只给几个历史名与对外名不同的 tab 起官网 id。
String _overviewId(HomeTab tab) => switch (tab) {
  HomeTab.dictionaries => 'lookup',
  HomeTab.srs => 'review',
  HomeTab.web => 'browser',
  _ => tab.name,
};

/// 两套设计系统：(设置里的 design_system 值, 原始产物文件名前缀)。
/// Apple 外观即设置 › 外观里的「Apple」（liquid glass），玻璃画质保持默认档。
const List<(String, String)> _kOverviewDesigns = <(String, String)>[
  ('material', 'overview-'),
  ('glass', 'overview-apple-'),
];

/// 查词页的演示查询：官网 demo 词库里词条最全的一个。
const String _kOverviewLookupQuery = '大好き';

/// 「App 全貌」：播种公有领域库 + 自拟演示数据，按主导航逐页抓图，M3E 与 Apple 各一套。
Future<void> _sceneOverview(_Ctx c) async {
  final WidgetTester tester = c.tester;
  final AppModel appModel = c.appModel;
  // 复习模块出厂开，但隔离库的首启迁移可能把它记成关；官网要拍到它。
  await appModel.setModuleEnabled(ModuleId.srs, true);
  // 有用户笔记时首次进复习页会先问一次「复习同步已升级」，截图里不要这个框。
  await appModel.prefsRepo.setSrsSync2MergeConfirmed(true);
  await _hold(tester, const Duration(seconds: 1));
  await seedSitePreviewLibrary(appModel, Directory(_kLibrary));
  await seedSitePreviewDownloads(appModel.database);
  await seedSitePreviewBrowserSites(appModel);
  // 查词页要有词典；视频 / 漫画等录屏场景之后也会用到，已导入时不重复导入。
  if (_kDemo.isNotEmpty && appModel.dictRepo.dictionaries.isEmpty) {
    await _importDemoDictionaries(appModel);
  }
  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp).first),
  );
  final SrsDbStore? srs = await container.read(srsStoreProvider.future);
  expect(srs, isNotNull, reason: '复习模块打开后应有复习库');
  await seedSitePreviewReview(srs!);
  container.read(srsStoreChangeFeedProvider.notifier).debugEmit();

  final List<HomeTab> tabs = homeActiveTabs(appModel.moduleVisibility);
  debugPrint(
    '[site-preview] overview tabs='
    '${tabs.map((HomeTab t) => '${t.name}->${_overviewId(t)}').join(',')}',
  );
  // 播种前首页已经建好，各库页的列表要重查一次。
  for (final HomeTab tab in tabs) {
    HomePage.debugSelectTab!(tab);
    await _hold(tester, const Duration(milliseconds: 800));
  }
  container.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
  HomeVideoPage.debugRefreshVideos?.call();
  await _resizeClient(tester, _kOverviewSize);

  final String designBefore =
      appModel.themeNotifier.designSystemPreference.designSystem;
  try {
    for (final (String design, String prefix) in _kOverviewDesigns) {
      await appModel.themeNotifier.designSystemPreference.setDesignSystem(
        design,
      );
      HomePage.debugSelectTab!(HomeTab.home);
      await _hold(tester, const Duration(seconds: 3));
      for (final HomeTab tab in tabs) {
        await _showOverviewTab(tester, tab);
        await _saveFrame(
          tester,
          File(p.join(c.out.path, '$prefix${_overviewId(tab)}.png')),
        );
      }
    }
  } finally {
    await appModel.themeNotifier.designSystemPreference.setDesignSystem(
      designBefore,
    );
  }
  HomePage.debugSelectTab!(HomeTab.home);
  await _hold(tester, const Duration(milliseconds: 800));
}

/// 切到 [tab] 并把它摆成官网要的样子；返回时画面已稳定可抓。
Future<void> _showOverviewTab(WidgetTester tester, HomeTab tab) async {
  switch (tab) {
    case HomeTab.browse:
      // 「浏览」默认落在发现页，没装在线源时几乎是空的；拍下载任务页。
      HomePage.debugOpenBrowseTab!(BrowseTab.downloads);
    case HomeTab.video:
      // 视频库「首页」分区只排继续观看（演示素材没有刮削出的作品行）；拍「系列」海报墙：
      // 演示素材是竖版海报，「全部视频」是横版卡，竖海报两侧只剩模糊填充（用户 11-30 指出）。
      // 系列页不按刮削门控（BUG-1839），独立视频也各自成卡。走页签自己的回调，与用户点页签同一条路径。
      HomePage.debugSelectTab!(tab);
      await _hold(tester, const Duration(milliseconds: 800));
      final Iterable<Widget> layouts = tester.widgetList(
        find.byWidgetPredicate(
          (Widget w) => w is LibraryLayout<VideoLibrarySection>,
        ),
      );
      expect(layouts, isNotEmpty, reason: '视频库外壳应已挂载');
      for (final Widget w in layouts) {
        (w as LibraryLayout<VideoLibrarySection>).spec.onSelect(
          VideoLibrarySection.series,
        );
      }
    case HomeTab.dictionaries:
      HomePage.debugSelectTab!(tab);
      await _hold(tester, const Duration(milliseconds: 1200));
      // 与浏览器扩展 / 深链查词同一条入口：排队一次查词，查词页可见时自己消费。
      DesktopLookupService.instance.triggerLookup(_kOverviewLookupQuery);
      final DictionaryPopupWebViewState? result = await _waitPopupWithEntries(
        tester,
      );
      expect(result, isNotNull, reason: '查词页应查出「$_kOverviewLookupQuery」的词条');
    default:
      HomePage.debugSelectTab!(tab);
  }
  // 封面解码 + 错峰进场动效走完。
  await _hold(tester, const Duration(milliseconds: 3500));
  // 演示素材没刮削身份，库页顶上会亮「N 部作品还没确认身份」提醒条：走它自己的「×」
  // 收起（只记本次会话），不进官网截图。
  final List<PendingIdentityBanner> banners = tester
      .widgetList<PendingIdentityBanner>(find.byType(PendingIdentityBanner))
      .toList();
  for (final PendingIdentityBanner banner in banners) {
    banner.onDismiss();
  }
  if (banners.isNotEmpty) {
    await _hold(tester, const Duration(milliseconds: 1200));
  }
}

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('官网预览：全貌截图 + 实机录屏', (WidgetTester tester) async {
    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    expect(_kOut, isNotEmpty, reason: '需要 --dart-define=SITE_PREVIEW_OUT');
    final Directory out = Directory(_kOut)..createSync(recursive: true);
    final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
    final FlutterExceptionHandler? oldHandler = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails d) {
      errors.add(d);
      debugPrint('[site-preview] FlutterError: ${d.exceptionAsString()}');
    };
    FakeAnkiConnect? anki;
    try {
      UpdateChecker.disableAutoCheckForTesting = true;
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
      final AppModel appModel = await readyAppModel(tester);
      // 更新视频可以在素材夹具里写 `theme`，让界面和片子同一个主题色。
      await appModel.themeNotifier.setAppThemeKey(
        _kUv.isEmpty
            ? 'm3-baseline'
            : (_uvJson()['theme'] as String?) ?? 'm3-baseline',
      );
      await appModel.themeNotifier.setBrightnessMode('light');
      await appModel.prefsRepo.setOnboardingFinished(value: true);
      await appModel.prefsRepo.setOnboardingHomeCardDismissed(value: true);
      // 视频库顶上「配置可选在线服务」横幅（缺 API key 的提示）不进官网截图。
      await appModel.prefsRepo.dismissVideoOnlineServicesSetup();
      await _hold(tester, const Duration(seconds: 2));

      anki = await FakeAnkiConnect.start();
      final _Ctx c = _Ctx(tester, appModel, anki, out);

      if (_wants('selftest')) {
        final RecordingWindow window = await _resizeClient(tester, _kSceneSize);
        final (
          SitePreviewRecording rec,
          SitePreviewTimeline tl,
          SitePreviewCursor cursor,
        ) = await c.begin(
          'selftest',
          window,
          const Offset(900, 600),
        );
        await cursor.moveTo(tester, const Offset(200, 150));
        await cursor.click(tester);
        await cursor.moveTo(tester, const Offset(640, 360));
        await _hold(tester, const Duration(seconds: 1));
        await c.end('selftest', rec, tl, cursor, posterMs: 500);
      }
      if (_wants('overview')) {
        expect(_kLibrary, isNotEmpty, reason: '全貌需要 SITE_PREVIEW_LIBRARY');
        await _sceneOverview(c);
      }
      final bool anyScene = <String>[
        'video',
        'audiobook',
        'manga',
        'gal',
      ].any(_wants);
      if (anyScene) {
        expect(_kDemo, isNotEmpty, reason: '录屏需要 SITE_PREVIEW_DEMO');
        // 全貌场景（查词页）可能已经导入过。
        if (appModel.dictRepo.dictionaries.isEmpty) {
          await _importDemoDictionaries(appModel);
        }
        await configureFakeAnkiConnect(tester, anki);
        if (_wants('video')) await _sceneVideo(c);
        if (_wants('manga')) await _sceneManga(c);
        if (_wants('gal')) await _sceneGal(c);
        if (_wants('audiobook')) await _sceneAudiobook(c);
      }
      // 版本更新视频（tool/update_video）：只在点名时录。
      bool uv(String scene) =>
          _kOnly.split(',').map((String s) => s.trim()).contains(scene);
      // 夹具的 `uiScale`：{场景: 倍数}，用软件自己的「界面缩放」把字放大（手机上看得清），
      // 不推镜、不裁画面。没写的场景是 1。
      final Map<String, Object?> uiScale =
          (_kUv.isEmpty
              ? null
              : _uvJson()['uiScale'] as Map<String, Object?>?) ??
          const <String, Object?>{};
      Future<bool> take(String scene) async {
        if (!uv(scene)) return false;
        // 更新视频里不拍窗口按钮：它们浮在封面和工具栏上，淡入淡出一丢帧就在抽。
        FushiDesktopTitleBar.setContentFullscreen(
          owner: _kUvBareWindow,
          enabled: true,
        );
        await appModel.themeNotifier.setAppUiScale(
          (uiScale[scene] as num?)?.toDouble() ?? 1,
        );
        return true;
      }

      if (<String>[
        'uv-yt',
        'uv-manga',
        'uv-paste',
        'uv-video',
        'uv-video2',
      ].any(uv)) {
        await _uvConfigureMiningTarget(appModel);
        if (!anyScene) await configureFakeAnkiConnect(tester, anki);
        // 有素材夹具时换成真词典（官网场景已导过 demo 词库就不再重复导）。
        if (_kUv.isNotEmpty || !anyScene) {
          await _uvImportDictionaries(appModel);
        }
      }
      if (await take('uv-yt')) await _sceneUvYoutube(c);
      if (await take('uv-home')) await _sceneUvHome(c);
      if (await take('uv-library')) await _sceneUvLibrary(c);
      if (await take('uv-apple')) await _sceneUvApple(c);
      if (await take('uv-manga')) await _sceneUvManga(c);
      if (await take('uv-paste')) await _sceneUvPaste(c);
      if (await take('uv-audiobook')) {
        await _sceneAudiobook(
          c,
          scene: 'uv-audiobook',
          size: _kUvSceneSize,
          fontSize:
              ((_uvJson()['audiobook'] as Map<String, Object?>?)?['fontSize']
                      as num?)
                  ?.toDouble(),
          lookup: false,
        );
      }
      if (await take('uv-video')) await _sceneUvVideo(c);
      if (await take('uv-video2')) {
        await _sceneUvVideo(c, scene: 'uv-video2', key: 'video2');
      }
      if (await take('uv-srs-card')) await _sceneUvSrsCard(c);
      if (await take('uv-lyrics')) await _sceneUvLyrics(c);
      if (await take('uv-voiced')) await _sceneUvVoiced(c);
      if (await take('uv-subtitle')) await _sceneUvSubtitle(c);
      if (await take('uv-subsearch')) await _sceneUvSubsearch(c);
      if (await take('uv-srs')) await _sceneUvSrs(c);
      if (await take('uv-srs-home')) await _sceneUvSrsHome(c);
      // 场景名写字面量：登记守卫（update_video_rig_guard_test）按源码核对派发。
      if (await take('uv-network')) await _sceneUvNetwork(c, 'uv-network');
      if (await take('uv-network2')) await _sceneUvNetwork(c, 'uv-network2');
      debugPrint(
        '[site-preview] done notes=${anki.notes.length} errors=${errors.length}',
      );
    } finally {
      FlutterError.onError = oldHandler;
      await anki?.close();
    }
  });
}

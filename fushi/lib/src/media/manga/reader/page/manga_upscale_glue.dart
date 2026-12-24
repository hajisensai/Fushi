/// 低清页 AI 超分的阅读器接线（设计文档 `docs/specs/2026-11-20-manga-upscale-design.md` §4；
/// L4 拆漫画页 State 第三轮从 `manga_fushi/upscale.part.dart` 收进来）。
///
/// 引擎（队列 / 预取 / 缓存 / 推理）在 Rust；这里只把阅读器的事实交给它：哪页被以多大的
/// 显示宽度请求（拦截器 → [noteDemand]）、当前页是哪页（[around]）、某页好了换图
/// （[_onReady] → 页面脚本 `__mangaSrReady` 把 `<img data-src>` 换成带 `sr=` 的 URL；
/// 整页与气泡放大层都从 `data-src` 取图）。在线直读章不做（页图是懒取的临时文件，
/// 不值得为它跑数秒推理）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/online_manga_reader_session.dart';
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart'
    show mangaTextBoxesOf;
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';
import 'package:fushi/src/media/manga/reader/manga_upscale_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_compute/fushi_compute.dart' show FfcUpscaleTier;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// 超分接线向页面要的东西：页会话（及其代次 / 卷作用域）、正文、WebView 控制器。
abstract interface class MangaUpscaleGlueHost {
  /// 页面还挂着（`State.mounted`）。
  bool get upscaleHostAlive;

  /// 当前页会话（开书 / 换章时换）；没装好为 null。
  MangaReaderSession? get upscaleHostPageSession;

  /// 当前页会话的代次（编进页图 URL）。
  int get upscaleHostPageSessionGeneration;

  /// 当前卷的页图作用域（编进页图 URL 与超分缓存身份）。
  String? get upscaleHostPageScope;

  /// 当前正文。
  MokuroPayload? get upscaleHostPayload;

  /// 当前 WebView 控制器（未建 / 已释放时为 null）。
  InAppWebViewController? get upscaleHostWebView;
}

/// 超分控制器的阅读器侧持有者：按偏好与页会话重建 [MangaUpscaleController]，
/// 把拦截器需求 / 当前页 / OCR 换框交给它，结果好了让页面换图。
class MangaUpscaleGlue {
  MangaUpscaleGlue({
    required MangaUpscaleGlueHost host,
    required MangaReaderSettingsController settings,
    required MangaReaderNavigator navigator,
  }) : _host = host,
       _settings = settings,
       _nav = navigator;

  final MangaUpscaleGlueHost _host;
  final MangaReaderSettingsController _settings;
  final MangaReaderNavigator _nav;

  MangaUpscaleController? _upscale;

  void dispose() {
    _upscale?.dispose();
    _upscale = null;
  }

  /// 按当前偏好与页会话重建超分控制器。[force]：换了页会话（开书 / 换章），旧控制器的页号作废。
  void sync({bool force = false}) {
    final FfcUpscaleTier? want = MangaUpscaleTier.fromPreference(
      _settings.preferences.aiUpscale,
    ).engineTier;
    final MangaReaderSession? session = _host.upscaleHostPageSession;
    final bool eligible =
        want != null &&
        session != null &&
        session is! OnlineMangaReaderSession &&
        _host.upscaleHostPageScope != null;
    final MangaUpscaleController? current = _upscale;
    if (!force && eligible && current != null && current.requested == want) {
      return;
    }
    current?.dispose();
    _upscale = null;
    if (!eligible) return;
    final MangaUpscaleController controller = MangaUpscaleController(
      requested: want,
      onReady: _onReady,
      onNotice: _onNotice,
    );
    _upscale = controller;
    controller.focus(_nav.currentPage);
    unawaited(controller.ensureActive());
  }

  /// 本页在超分缓存里的身份：卷作用域 + 会话给的稳定页身份。
  String? _identity(int page) {
    final MangaReaderSession? session = _host.upscaleHostPageSession;
    final String? scope = _host.upscaleHostPageScope;
    if (session == null || scope == null) return null;
    if (page < 0 || page >= session.pageCount) return null;
    return '$scope|${session.cacheIdentity(page)}';
  }

  Float32List _boxes(int page) {
    final List<MokuroImage>? images = _host.upscaleHostPayload?.images;
    if (images == null || page < 0 || page >= images.length) {
      return Float32List(0);
    }
    return mangaTextBoxesOf(images[page]);
  }

  /// 本页当前（按现有文字框）的超分结果已在缓存里时返回它的标签。
  String? tagIfCached(int page) {
    final MangaUpscaleController? controller = _upscale;
    final String? identity = _identity(page);
    if (controller == null || identity == null) return null;
    final String? tag = controller.tagFor(_boxes(page));
    if (tag == null || !controller.isCached(identity, tag)) return null;
    return tag;
  }

  /// URL 上的 `sr=` 标签对应的结果文件（没有 / 被淘汰 / 超分已关返回 null）。
  String? cachedPath(int page, String tag) {
    final MangaUpscaleController? controller = _upscale;
    final String? identity = _identity(page);
    if (controller == null || identity == null) return null;
    return controller.cachedPath(identity, tag);
  }

  /// 拦截器看到本页以 [fitWidth] 的显示宽度被请求：显示得比原图大才值得超分。
  void noteDemand(
    int page,
    int? fitWidth,
    Future<Uint8List> Function() loadSource,
  ) {
    final MangaUpscaleController? controller = _upscale;
    final List<MokuroImage>? images = _host.upscaleHostPayload?.images;
    if (controller == null ||
        fitWidth == null ||
        images == null ||
        page < 0 ||
        page >= images.length) {
      return;
    }
    final double sourceWidth = images[page].size.width;
    if (!mangaUpscaleWanted(fitWidth: fitWidth, sourceWidth: sourceWidth)) {
      return;
    }
    controller.lastRatio = fitWidth / sourceWidth;
    _request(page, loadSource);
  }

  void _request(int page, Future<Uint8List> Function() loadSource) {
    final MangaUpscaleController? controller = _upscale;
    final String? identity = _identity(page);
    if (controller == null || identity == null) return;
    // 引擎按当前页取舍任务（窗口外的直接丢）：每次提交前把读者此刻所在的页告诉它。控制器是在页会话装上时
    // 建的，那时恢复进度还没落到当前页，单靠建时的页号会把恢复到的那页当成「翻走了」丢掉。
    controller.focus(_nav.currentPage);
    unawaited(
      controller
          .request(
            page: page,
            pageIdentity: identity,
            boxes: _boxes(page),
            loadSource: loadSource,
          )
          .catchError((Object error, StackTrace stackTrace) {
            ErrorLogService.instance.log(
              'MangaFushiPage.upscale',
              error,
              stackTrace,
            );
          }),
    );
  }

  /// 当前页变了：引擎换优先级，并往后预取（沿用最近一次请求的放大比例判断值不值得）。
  void around(int page) {
    final MangaUpscaleController? controller = _upscale;
    final MangaReaderSession? session = _host.upscaleHostPageSession;
    if (controller == null || session == null) return;
    controller.focus(page);
    if (controller.lastRatio < kMangaUpscaleMinRatio) return;
    final int last = math.min(
      session.pageCount - 1,
      page + controller.prefetchWindow,
    );
    for (int next = page + 1; next <= last; next++) {
      final int target = next;
      _request(target, () async => (await session.page(target)).bytes);
    }
  }

  /// 后台 OCR 换了本页的文字框：按新框重做（标签变了，旧结果不再匹配）。
  void afterOcrChange(int page) {
    final MangaUpscaleController? controller = _upscale;
    final MangaReaderSession? session = _host.upscaleHostPageSession;
    if (controller == null ||
        session == null ||
        controller.lastRatio < kMangaUpscaleMinRatio) {
      return;
    }
    _request(page, () async => (await session.page(page)).bytes);
  }

  void _onReady(int page) {
    if (!_host.upscaleHostAlive) return;
    final List<MokuroImage>? images = _host.upscaleHostPayload?.images;
    final String? tag = tagIfCached(page);
    if (images == null || page >= images.length || tag == null) return;
    final String url = mangaImageUrl(
      images[page].url,
      useCustomScheme: webViewUsesCustomSchemeTransport,
      version: _host.upscaleHostPageSessionGeneration,
      scope: _host.upscaleHostPageScope,
      upscaleTag: tag,
    );
    unawaited(
      _host.upscaleHostWebView?.evaluateJavascript(
        source:
            'window.__mangaSrReady && '
            'window.__mangaSrReady($page, ${jsonEncode(url)});',
      ),
    );
  }

  void _onNotice(MangaUpscaleNotice notice) {
    if (!_host.upscaleHostAlive) return;
    switch (notice) {
      case MangaUpscaleNotice.downloading:
        FushiToast.show(msg: t.manga_reader_ai_upscale_downloading);
      case MangaUpscaleNotice.lightOnly:
        FushiToast.show(msg: t.manga_reader_ai_upscale_light_only);
      case MangaUpscaleNotice.cpuFallback:
        // 详细退回原因 toast 文案随后续 UI 透明化 PR 补齐，此处保持 switch 完备。
        break;
      case MangaUpscaleNotice.unavailable:
        FushiToast.show(
          msg: t.manga_reader_ai_upscale_unavailable,
          severity: ToastSeverity.warning,
        );
    }
  }
}

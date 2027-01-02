import 'dart:async';
import 'dart:convert' show base64Encode;
import 'dart:io' show Platform;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart'
    show LinuxWebViewRuntime, LinuxWebViewRuntimeStatus;
import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart'
    show AudiobookClipEmphasisRange, splitAudiobookClipEmphasis;
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/models/cjk_font_families.dart' show CjkFontStyle;
import 'package:fushi/src/models/content_font_chain.dart'
    show contentFontFamilyCss, htmlLanguageTag, isKnownNonCjkLanguage;
import 'package:fushi/src/reader/vertical_glyph_features.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubRubyAnnotation;

/// TODO-1167：单帧 takeScreenshot 的超时上限，对齐 load 的 8s 语义（截图原来无超时，
/// 卡死会永久挂住整条导出管线 → 表现为卡死/ANR）。
const Duration _kClipScreenshotTimeout = Duration(seconds: 8);

/// 片段视频画面的 HTML：整段句子排进一个 `#clip` 块，横排 / 竖排只差 `writing-mode`
/// （竖排沿用阅读器的 `vertical-rl` + `text-orientation: mixed`），逐句高亮由
/// `__clipSetActive(i)` 切 `.current`（-1 = 不高亮，静态卡用）。
///
/// 振假名按阅读器正文同一种标记画：`<ruby>基底<rt>读音</rt></ruby>`，显示方式跟随
/// [AudiobookClipTextLayout.furigana]（阅读器 `furiganaMode`）。选区强调包 `.clip-sel`；
/// 一颗 ruby 与强调区间有交集就整颗强调（基底不拆开）。
String buildAudiobookClipHtml({
  required List<AudiobookClipTextSegment> segments,
  required AudiobookClipTextLayout layout,
}) {
  final String bg = _clipColorToCssRgba(layout.background);
  final String fg = _clipColorToCssRgba(layout.foreground);
  final String highlight = _clipColorToCssRgba(layout.highlight);
  final String fontSize = _num(layout.fontSize);
  final String lineHeight = _num(layout.lineHeight);
  final String padding = _num(layout.padding);

  final StringBuffer cueHtml = StringBuffer();
  for (int i = 0; i < segments.length; i++) {
    cueHtml.write(
      '<span class="clip-cue" data-index="$i">'
      '${_cueInnerHtml(segments[i])}</span>',
    );
    // TODO-1127：把该句后夹带的 EPUB 插图按序注成 data-uri <img> 块（随阅读顺序排在
    // 该句之后）。绝大多数句子 images 为空 → 无输出。
    for (final Uint8List image in segments[i].images) {
      cueHtml.write('<img class="clip-img" src="${_imageDataUri(image)}">');
    }
  }

  return _kClipHtmlHead
      .replaceAll(r'$HTMLLANG', _htmlLangAttr(layout.contentLanguage))
      .replaceAll(
        r'$FONTFAMILY',
        contentFontFamilyCss(
          languageTag: layout.contentLanguage,
          platform: defaultTargetPlatform,
          style: CjkFontStyle.serif,
          fallbackWhenUnknown: !isKnownNonCjkLanguage(layout.contentLanguage),
        ),
      )
      .replaceAll(
        r'$WRITINGMODE',
        layout.vertical ? 'vertical-rl' : 'horizontal-tb',
      )
      .replaceAll(
        r'$VERTICALFEATURES',
        layout.vertical ? VerticalGlyphFeatures.declaration() : '',
      )
      .replaceAll(r'$FURIGANA', _furiganaCss(layout.furigana))
      .replaceAll(r'$BG', bg)
      .replaceAll(r'$FG', fg)
      .replaceAll(r'$HIGHLIGHT', highlight)
      .replaceAll(r'$FONTSIZE', fontSize)
      .replaceAll(r'$LINEHEIGHT', lineHeight)
      .replaceAll(r'$PADDING', padding)
      .replaceAll(r'$CUES', cueHtml.toString());
}

/// 振假名显示方式 → CSS。字号 / 淡化幅度与阅读器 `_furiganaCss` 同值（0.45em /
/// opacity 0.45），导出画面与阅读器正文观感一致。
String _furiganaCss(AudiobookClipFurigana furigana) => switch (furigana) {
  AudiobookClipFurigana.hidden => 'rt { display: none; }',
  AudiobookClipFurigana.dimmed => 'rt { font-size: 0.45em; opacity: 0.45; }',
  AudiobookClipFurigana.shown => 'rt { font-size: 0.45em; }',
};

/// 一句的内层 HTML：普通文字按选区强调切段（[splitAudiobookClipEmphasis]，与强调
/// 判定同一切分），ruby 整颗输出。越界 / 乱序的 ruby 跳过（按普通文字画），不抛。
String _cueInnerHtml(AudiobookClipTextSegment segment) {
  final String text = segment.text;
  final AudiobookClipEmphasisRange? emphasis = segment.emphasis;
  final StringBuffer sb = StringBuffer();

  void plain(int from, int to) {
    if (to <= from) return;
    AudiobookClipEmphasisRange? local;
    if (emphasis != null && emphasis.start < to && emphasis.end > from) {
      local = AudiobookClipEmphasisRange(
        start: (emphasis.start < from ? from : emphasis.start) - from,
        end: (emphasis.end > to ? to : emphasis.end) - from,
      );
    }
    for (final ({String text, bool emphasized}) part
        in splitAudiobookClipEmphasis(text.substring(from, to), local)) {
      final String escaped = _escapeHtml(part.text);
      sb.write(
        part.emphasized ? '<span class="clip-sel">$escaped</span>' : escaped,
      );
    }
  }

  int cursor = 0;
  for (final EpubRubyAnnotation ruby in segment.rubies) {
    if (ruby.start < cursor ||
        ruby.end > text.length ||
        ruby.end <= ruby.start) {
      continue;
    }
    plain(cursor, ruby.start);
    final String rubyHtml =
        '<ruby>${_escapeHtml(text.substring(ruby.start, ruby.end))}'
        '<rt>${_escapeHtml(ruby.reading)}</rt></ruby>';
    final bool emphasized =
        emphasis != null &&
        emphasis.start < ruby.end &&
        emphasis.end > ruby.start;
    sb.write(emphasized ? '<span class="clip-sel">$rubyHtml</span>' : rubyHtml);
    cursor = ruby.end;
  }
  plain(cursor, text.length);
  return sb.toString();
}

/// 画面文档的 `lang` 属性（含前导空格）；语言未知时不标（不猜）。原先写死 `ja`，中文 /
/// 英文书的分享图字形回退也按日文挑。
String _htmlLangAttr(String? contentLanguage) {
  final String? tag = htmlLanguageTag(contentLanguage);
  return tag == null ? '' : ' lang="$tag"';
}

/// 片段画面 HTML 模板。占位符（$HTMLLANG/$FONTFAMILY/$WRITINGMODE/$VERTICALFEATURES/$FURIGANA/$BG/$FG/$HIGHLIGHT/
/// $FONTSIZE/$LINEHEIGHT/$PADDING/$CUES）由 [buildAudiobookClipHtml] 替换。
const String _kClipHtmlHead = r'''
<!DOCTYPE html>
<html$HTMLLANG>
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0, user-scalable=no">
<style>
* { margin: 0; padding: 0; box-sizing: border-box; }
html, body { width: 100%; height: 100%; background: $BG; overflow: hidden; }
body {
  display: flex;
  align-items: center;
  justify-content: center;
  padding: $PADDINGpx;
  font-family: $FONTFAMILY;
}
#clip {
  writing-mode: $WRITINGMODE;
  text-orientation: mixed;$VERTICALFEATURES
  max-width: 100%;
  max-height: 100%;
  overflow: hidden;
  color: $FG;
  font-size: $FONTSIZEpx;
  line-height: $LINEHEIGHT;
  font-weight: 700;
  text-align: start;
}
/* 振假名：竖排在字右侧、横排在字上方（over 即书写方向的「上」）。 */
ruby { ruby-position: over; }
rt { font-weight: 400; }
$FURIGANA
/* BUG-808：每个 cue 都常驻同一 padding/border-radius（背景透明），逐句高亮时
   `.current` 只换 background-color，不改盒子占位尺寸，否则高亮句被撑大、挤动后续
   所有句 → 整段文字逐帧重新排版抖动。「高亮只改外观不改布局」。 */
.clip-cue {
  border-radius: 0.18em;
  padding: 0.08em 0.12em;
  background-color: transparent;
}
.clip-cue.current {
  background-color: $HIGHLIGHT;
}
/* 拍板 GQoBc2cIjq：卡片显示整段句子时，用户选区那部分加下划线。下划线放在振假名
   的对侧（横排在字下、竖排在字左），不与注音相撞；只加装饰不改盒子尺寸。 */
.clip-sel {
  text-decoration: underline;
  text-decoration-thickness: 0.08em;
  text-underline-position: under left;
  text-underline-offset: 0.12em;
}
.clip-img {
  display: block;
  max-width: 92%;
  max-height: 60%;
  margin: 0.4em auto;
  object-fit: contain;
}
</style>
</head>
<body>
<div id="clip">$CUES</div>
<script>
var __clipCurrent = -1;
var __clipCues = document.querySelectorAll(".clip-cue");
window.__clipSetActive = function(i) {
  if (__clipCurrent >= 0 && __clipCurrent < __clipCues.length) {
    __clipCues[__clipCurrent].classList.remove("current");
  }
  __clipCurrent = i;
  if (i >= 0 && i < __clipCues.length) {
    __clipCues[i].classList.add("current");
  }
};
window.__clipFit = function() {
  var el = document.getElementById("clip");
  if (!el) return;
  var base = parseFloat(getComputedStyle(el).fontSize) || 24;
  var min = 12;
  var size = base;
  var guard = 0;
  while (guard < 40 && size > min &&
      (el.scrollWidth > el.clientWidth || el.scrollHeight > el.clientHeight)) {
    size = Math.max(min, size * 0.94);
    el.style.fontSize = size + "px";
    guard++;
  }
};
</script>
</body>
</html>
''';

/// 离屏渲片段画面：用 headless WebView 把整段句子排一次（[buildAudiobookClipHtml]），
/// 按 [highlightIndices] 逐个切当前句高亮并截一张 PNG（-1 = 不高亮）。HTML 只装一次，
/// 每帧只经 JS 换 `.current` 再截图。横排 / 竖排同一路径。
///
/// 流式契约见 [AudiobookClipFrameSink]：某帧失败传 null，调用方据此放弃整次导出。
Future<void> renderAudiobookClipFramesViaWebView({
  required List<AudiobookClipTextSegment> segments,
  required AudiobookClipTextLayout layout,
  required AudiobookClipFrameSink onFrame,
  List<int>? highlightIndices,
}) async {
  final List<int> indices =
      highlightIndices ??
      List<int>.generate(segments.length, (int i) => i, growable: false);
  if (indices.isEmpty) return;

  final String html = buildAudiobookClipHtml(
    segments: segments,
    layout: layout,
  );
  final Size size = Size(layout.width.toDouble(), layout.height.toDouble());
  final Completer<void> loaded = Completer<void>();
  HeadlessInAppWebView? headless;
  // renderer 子进程死了：这条导出管线**不能重建**（一次性离屏渲染，重开一遍
  // 也只会在同样的内存压力下再死一次），只能立刻收尾让调用方回退单句静态。
  // 但 `onRenderProcessGone` 这个回调**必须传**——Java 侧
  // (`InAppWebViewClientCompat.onRenderProcessGone`) 只有拿到非 null 回调才
  // `return true`，否则默认动作是杀掉整个 app 进程。
  bool rendererDead = false;
  final WebViewDeathGuard deathGuard = WebViewDeathGuard(
    surface: 'audiobook_clip_offscreen',
    flushBeforeRebuild: () async {
      rendererDead = true;
      // 解开 8s 等待：renderer 已死，onLoadStop 永远不会来了。
      if (!loaded.isCompleted) loaded.complete();
    },
  );

  try {
    headless = HeadlessInAppWebView(
      initialSize: size,
      initialData: InAppWebViewInitialData(
        data: html,
        mimeType: 'text/html',
        encoding: 'utf-8',
        baseUrl: WebUri('https://fushi.local/clip'),
      ),
      initialSettings: InAppWebViewSettings(
        transparentBackground: false,
        supportZoom: false,
        disableVerticalScroll: true,
        disableHorizontalScroll: true,
        disableContextMenu: true,
      ),
      onLoadStop: (InAppWebViewController controller, WebUri? url) {
        if (!loaded.isCompleted) loaded.complete();
      },
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(deathGuard.handleWebContentTerminated()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(
                deathGuard.handleDeath(
                  didCrash: detail.didCrash,
                  rendererPriorityAtExit: detail.rendererPriorityAtExit,
                ),
              ),
    );
    await headless.run();

    var gotLoad = true;
    await loaded.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {
        gotLoad = false;
      },
    );
    if (!gotLoad) {
      ErrorLogService.instance.log(
        'AudiobookClipWebViewRender.loadTimeout',
        'offscreen clip WebView never reported onLoadStop within 8s (segments=${segments.length})',
        StackTrace.current,
      );
    }
    if (rendererDead) {
      ErrorLogService.instance.log(
        'AudiobookClipWebViewRender.rendererGone',
        'offscreen clip renderer died before layout '
            '(segments=${segments.length}); falling back to static',
        StackTrace.current,
      );
      // 发一帧 null 让调用方回退单句静态（与 noController 分支同一契约）。
      await onFrame(indices.first, null);
      return;
    }

    try {
      await headless.setSize(size);
    } catch (_) {
      // setSize non-fatal: initialSize is the primary size.
    }

    final InAppWebViewController? controller = headless.webViewController;
    if (controller == null) {
      ErrorLogService.instance.log(
        'AudiobookClipWebViewRender.noController',
        'headless webViewController null after run (segments=${segments.length})',
        StackTrace.current,
      );
      // 发一帧 null，让调用方回退单句静态（流式回调下不再返回 List）。
      await onFrame(indices.first, null);
      return;
    }

    await Future<void>.delayed(const Duration(milliseconds: 120));
    await controller.evaluateJavascript(
      source: 'window.__clipFit && window.__clipFit();',
    );
    await Future<void>.delayed(const Duration(milliseconds: 32));

    for (final int idx in indices) {
      if (rendererDead) {
        // renderer 死在逐帧循环中途：剩下的 evaluateJavascript/takeScreenshot
        // 只会抛或挂满超时，直接以 null 帧收尾让调用方回退。
        ErrorLogService.instance.log(
          'AudiobookClipWebViewRender.rendererGone',
          'offscreen clip renderer died mid-loop (frame=$idx, '
              'segments=${segments.length}); falling back to static',
          StackTrace.current,
        );
        await onFrame(idx, null);
        return;
      }
      await controller.evaluateJavascript(
        source: 'window.__clipSetActive && window.__clipSetActive($idx);',
      );
      await Future<void>.delayed(const Duration(milliseconds: 48));
      Uint8List? shot;
      try {
        // TODO-1167：takeScreenshot 加超时。load 已有 8s 超时但截图原来没有，单帧
        // takeScreenshot 卡死会永久挂住整条导出管线（native 位图迟迟不回）→ 卡死/ANR。
        // 超时该帧记 null，调用方走单句静态回退，绝不无限等。
        shot = await controller.takeScreenshot().timeout(
          _kClipScreenshotTimeout,
        );
        if (shot == null) {
          ErrorLogService.instance.log(
            'AudiobookClipWebViewRender.screenshotNull',
            'takeScreenshot returned null for clip frame '
                '(highlight=$idx, segments=${segments.length})',
            StackTrace.current,
          );
        }
      } on TimeoutException catch (e, st) {
        ErrorLogService.instance.log(
          'AudiobookClipWebViewRender.screenshotTimeout',
          'takeScreenshot exceeded ${_kClipScreenshotTimeout.inSeconds}s '
              '(highlight=$idx, segments=${segments.length}); frame skipped, '
              'caller falls back to static. $e',
          st,
        );
        shot = null;
      } catch (e, st) {
        ErrorLogService.instance.log(
          'AudiobookClipWebViewRender.screenshotThrew',
          e,
          st,
        );
        shot = null;
      }
      // 流式消费该帧（编码 + 落盘由调用方在后台 isolate 做），随即释放本帧内存。
      final bool keepGoing = await onFrame(idx, shot);
      if (!keepGoing) return;
    }
  } catch (e, st) {
    ErrorLogService.instance.log(
      'AudiobookClipWebViewRender.clipWebViewThrew',
      e,
      st,
    );
    // 发一帧 null 让调用方回退单句静态（流式回调下不再返回 List）。
    try {
      await onFrame(indices.first, null);
    } catch (_) {}
  } finally {
    try {
      await headless?.dispose();
    } catch (e) {
      debugPrint('[AudiobookClipWebViewRender] headless dispose failed: $e');
    }
  }
}

/// 静态卡：整段句子一张图、不高亮任何一句（逐句高亮渲染失败时的回退画面，文字与
/// 振假名和动态画面完全相同）。复用 [renderAudiobookClipFramesViaWebView]。
Future<Uint8List?> renderAudiobookClipStillViaWebView({
  required List<AudiobookClipTextSegment> segments,
  required AudiobookClipTextLayout layout,
}) async {
  Uint8List? result;
  await renderAudiobookClipFramesViaWebView(
    segments: segments,
    layout: layout,
    highlightIndices: const <int>[-1],
    onFrame: (int highlightIndex, Uint8List? pngBytes) async {
      result = pngBytes;
      return false; // 静态卡只需一帧。
    },
  );
  return result;
}

/// Color to rgba(r,g,b,a) CSS string, mirroring reader readerColorToCssRgba
/// (channel (c*255).round().clamp(0,255), alpha 2 decimals) without pulling the
/// giant reader page in for a 3-line helper.
String _clipColorToCssRgba(Color c) {
  final int r = (c.r * 255.0).round().clamp(0, 255);
  final int g = (c.g * 255.0).round().clamp(0, 255);
  final int b = (c.b * 255.0).round().clamp(0, 255);
  return 'rgba($r,$g,$b,${c.a.toStringAsFixed(2)})';
}

String _num(double v) {
  if (v == v.roundToDouble()) return v.toInt().toString();
  return v.toString();
}

/// 把插图字节编码成 data-uri（按魔数区分 PNG/JPEG，其它按 png 兜底——浏览器仍会按真实
/// 字节嗅探解码）。供竖排 WebView 帧把 EPUB 插图内联进 HTML（TODO-1127）。
String _imageDataUri(Uint8List bytes) {
  final String mime = _imageMimeType(bytes);
  return 'data:$mime;base64,${base64Encode(bytes)}';
}

/// 按文件头魔数判断图片 MIME：JPEG（FF D8 FF）/ PNG（89 50 4E 47）/ GIF（47 49 46）/
/// WebP（RIFF....WEBP）；无法识别按 image/png 兜底。
String _imageMimeType(Uint8List b) {
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (b.length >= 4 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return 'image/png';
  }
  if (b.length >= 3 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return 'image/gif';
  }
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return 'image/webp';
  }
  return 'image/png';
}

String _escapeHtml(String text) {
  return text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
}

/// 片段导出缺哪个 WebView 运行时（导出只剩 HTML 渲染一条路，见 BUG-6137）。
enum AudiobookClipMissingRuntime {
  /// Linux：WPE WebKit 实现库没加载（或 user namespace 受限）。
  linuxWpe,

  /// Windows：没装 Microsoft Edge WebView2 Runtime。
  windowsWebView2,
}

/// 纯判定：由探测结果得出缺什么运行时，`null` = 运行时可用（或平台不涉及）。
/// 与平台 / 插件无关，便于单测。
AudiobookClipMissingRuntime? audiobookClipMissingRuntimeFrom({
  required bool isLinux,
  required bool isWindows,
  LinuxWebViewRuntimeStatus? linuxStatus,
  String? windowsWebView2Version,
}) {
  if (isLinux && linuxStatus != null && !linuxStatus.available) {
    return AudiobookClipMissingRuntime.linuxWpe;
  }
  if (isWindows &&
      (windowsWebView2Version == null || windowsWebView2Version.isEmpty)) {
    return AudiobookClipMissingRuntime.windowsWebView2;
  }
  return null;
}

/// 导出入口的前置探测：复用插件现有的运行时判据（Linux `LinuxWebViewRuntime`，
/// Windows `WebViewEnvironment.getAvailableVersion`），在开始裁音频 / 渲染之前就
/// 说清缺什么，而不是渲染到一半才以 textRenderFailed 失败。探测本身抛错时不拦截
/// （交给渲染步的既有失败路径与日志）。
Future<AudiobookClipMissingRuntime?> probeAudiobookClipMissingRuntime() async {
  try {
    if (Platform.isLinux) {
      return audiobookClipMissingRuntimeFrom(
        isLinux: true,
        isWindows: false,
        linuxStatus: await LinuxWebViewRuntime.status(),
      );
    }
    if (Platform.isWindows) {
      return audiobookClipMissingRuntimeFrom(
        isLinux: false,
        isWindows: true,
        windowsWebView2Version: await WebViewEnvironment.getAvailableVersion(),
      );
    }
  } catch (e, st) {
    ErrorLogService.instance.log(
      'AudiobookClipWebViewRender.probeRuntime',
      e,
      st,
    );
  }
  return null;
}

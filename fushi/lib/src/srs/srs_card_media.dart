/// 卡面里的媒体引用改写：Anki 字段里的 `<img src="x.png">` / `<video src>` / CSS
/// `url(x)` 是相对媒体库的裸文件名，`[sound:x.mp3]` 是 Anki 的声音标记。WebView
/// 拿不到「媒体库」这个概念，这里把它们换成：
///
/// - 裸文件名 → 卡面专属虚拟域上的绝对 URL（[srsMediaUrlPrefix]），由卡面 WebView 的
///   拦截器从 `SrsMediaStore` 供字节（Android / Windows 拦 `https://srs.local/`，
///   iOS / macOS / Linux 走自定义 scheme `fushi-srs://`，与漫画 / 阅读器同一套判据）；
/// - `[sound:x]` → 一个播放按钮，点了经 JS 桥交给 Dart 播放（复用 app 的音频播放器）。
///
/// 纯函数，不依赖 Flutter，单测直接调。
library;

import 'package:fushi_core/fushi_core.dart' show mimeTypeForFilePath;
import 'package:fushi_engine/srs/srs_card_tts.dart' show SrsTtsSound;

import 'package:fushi/src/srs/srs_fushi_card_fields.dart'
    show srsDecodeEntities;
import 'package:fushi/src/srs/srs_html_scan.dart';
import 'package:fushi/src/srs/srs_sound_tag.dart';

/// 卡面媒体的虚拟域。必须与阅读器 `fushi.local`、漫画 `manga.local` 互异。
const String kSrsMediaHost = 'srs.local';

/// 自定义 scheme 平台（iOS / macOS / Linux）上的卡面媒体 scheme。
const String kSrsMediaScheme = 'fushi-srs';

/// 媒体路径前缀。
const String kSrsMediaPath = '/media/';

/// `[sound:]` 播放键的类名：Fushi 自己的样式类 + Anki reviewer 的 `replay-button soundLink`。
const String kSrsSoundButtonClasses = 'fushi-srs-sound replay-button soundLink';

/// 卡面 JS 桥：播放 `[sound:]` 的 handler 名。
const String kSrsPlaySoundHandler = 'onSrsPlaySound';

/// 卡面媒体 URL 前缀（[customScheme] = 本平台走自定义 scheme）。
String srsMediaUrlPrefix({required bool customScheme}) => customScheme
    ? '$kSrsMediaScheme://$kSrsMediaHost$kSrsMediaPath'
    : 'https://$kSrsMediaHost$kSrsMediaPath';

/// [url] 是不是卡面外壳页自己（媒体前缀本身，不带文件名、不带查询；fragment 不论）。
///
/// 外壳就挂在媒体前缀上（BUG-5618）：卡片脚本运行时拼出的相对名（`img.src = '_x.webp'`）
/// 天然解析到媒体域，`#锚点` / `location.href = '#x'` / SVG `url(#id)` 也天然是同文档引用，
/// 与 Anki 从媒体文件夹出卡一致。
bool srsIsCardShellUrl(Uri url) =>
    url.host == kSrsMediaHost &&
    (url.scheme == 'https' || url.scheme == kSrsMediaScheme) &&
    url.path == kSrsMediaPath &&
    !url.hasQuery;

/// `src` / `poster` 属性：带引号（组 2 引号、组 3 值）或不带引号（组 4，`<img src=x.jpg>`）。
/// 只给 [srsCardReferencedMedia] 在脚本以外粗扫用（宁多勿少，注释 / 文字里的也算上，远程刷卡
/// 好预取）；卡面改写走 [srsRewriteHtml] 的属性回调，不用它。
final RegExp _srcAttr = RegExp(
  r'''(\s(?:src|poster)\s*=\s*)(?:(["'])([^"']*)\2|([^\s"'=<>`]+))''',
  caseSensitive: false,
);

/// CSS 的 `url(…)`。前面不能紧挨标识符字符：`glyphUrl(c, i)`、`toUrl(x)` 不是 CSS 函数（BUG-5617）。
final RegExp _cssUrl = RegExp(
  r'''(?<![\w$\\-])url\(\s*(["']?)([^"')]+)\1\s*\)''',
  caseSensitive: false,
);

/// 卡面改写要换成媒体 URL 的属性。
const Set<String> _mediaAttrs = <String>{'src', 'poster'};
final RegExp _schemePrefix = RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*:');

/// 是不是「媒体库里的裸文件名」：不带 scheme、不以 `/` `#` 开头、不含路径分隔符。
bool srsIsBareMediaName(String raw) {
  final String s = raw.trim();
  if (s.isEmpty) return false;
  if (s.startsWith('/') || s.startsWith('#') || s.startsWith('.')) return false;
  if (_schemePrefix.hasMatch(s)) return false;
  if (s.contains('/') || s.contains(r'\')) return false;
  return true;
}

/// 媒体 URL。`'` 也编码（`encodeComponent` 不编码它）：URL 可能落进单引号属性里。
String _mediaUrl(String prefix, String rawName) =>
    '$prefix${Uri.encodeComponent(srsUnescapeMediaName(rawName.trim())).replaceAll("'", '%27')}';

/// `[sound:x]` 渲染成的播放按钮（内联 SVG 三角，样式见 [kSrsCardMediaCss]）。
///
/// 同时带 Anki reviewer 给 `[sound:]` 的类名 `replay-button soundLink`：导入的模板按它找音频键
/// （eggrolls 背面 `document.querySelector('.VocabAudio .replay-button').click()` 强制播单词音频，
/// 模板 CSS 也按它画键；反馈 uCPhpeCM35）。点击仍由 [kSrsCardMediaScript] 按 `data-sound` 接管。
///
/// 朗读键（`[sound:fushi-tts:…]`，srs_card_tts.dart）画成喇叭、多一个类名 `fushi-srs-tts`，
/// 无障碍标签是要念的文字（不是编码后的伪名字）。
String srsSoundButtonHtml(String name) {
  final String raw = srsSoundTagName(name);
  final String n = srsEscapeHtml(raw);
  final SrsTtsSound? tts = SrsTtsSound.parse(raw);
  if (tts != null) {
    return '<button type="button" class="$kSrsSoundButtonClasses fushi-srs-tts" '
        'data-sound="$n" aria-label="${srsEscapeHtml(tts.text)}">'
        '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true">'
        '<path d="M3 9v6h4l5 5V4L7 9H3zm13.5 3A4.5 4.5 0 0 0 14 7.97v8.05'
        'A4.5 4.5 0 0 0 16.5 12z" fill="currentColor"/></svg></button>';
  }
  return '<button type="button" class="$kSrsSoundButtonClasses" data-sound="$n" '
      'aria-label="$n">'
      '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true">'
      '<path d="M8 5v14l11-7z" fill="currentColor"/></svg></button>';
}

/// 对 [html] 里 `<script>` 元素**以外**的每一段文字做 [rewrite]，脚本元素（含起止标签）原样保留。
///
/// 卡面上按文本改写卡片 HTML 的步骤（`[sound:]` 换按钮、媒体引用清点）都经这里：脚本是模板
/// 作者的代码，不动它（BUG-5886：脚本里的 ` src="` / `url(` / `[sound:]` 字样被换成带引号的 URL /
/// 按钮 HTML，模板脚本语法错误、整段不执行）。脚本边界按 HTML 词法定位
/// （[srsHtmlRawElementSpans]，与 [srsRewriteHtml] 同一台扫描器）：注释里写着字面 `<script>`、
/// 属性值里的 `</script>` 都不会让边界错切（BUG-5617；以前按正则 `<script…</script>` 切，
/// 会从注释一路吞到后面真正的 `</script>`）。
String srsMapOutsideScripts(
  String html,
  String Function(String chunk) rewrite,
) {
  // 与词法一样不分大小写（`<Script>` 也是脚本）。
  if (!html.toLowerCase().contains('<script')) return rewrite(html);
  final StringBuffer out = StringBuffer();
  int last = 0;
  for (final (int start, int end) in srsHtmlRawElementSpans(html, 'script')) {
    out
      ..write(rewrite(html.substring(last, start)))
      ..write(html.substring(start, end));
    last = end;
  }
  out.write(rewrite(html.substring(last)));
  return out.toString();
}

/// 卡面正文的媒体改写（见文件头）：
///
/// - `[sound:x]`：脚本以外换成播放按钮（[srsMapOutsideScripts]）；脚本里的 `[sound:]` 字样不动
///   （BUG-5886，用户报的正是模板脚本里的这类字面量被换成按钮 HTML 后脚本整段失效）；
/// - 标签的 `src` / `poster` 属性：裸文件名换成媒体 URL（按 HTML 语境，[srsRewriteHtml]，BUG-5617）；
/// - `style` 属性与 `<style>` 元素里的 CSS `url(…)`：同上，改写后按原引号转义回属性；
/// - `<script>` 内容、注释、文字里的 `src=` / `url(` 字样一律不碰。脚本运行时才拼出来的相对
///   文件名相对外壳页自己的地址解析——外壳就挂在媒体前缀上（[srsIsCardShellUrl]，BUG-5618），
///   落到同一个媒体域。
String srsLocalizeCardHtml(String html, {required String urlPrefix}) {
  final String out = srsMapOutsideScripts(
    html,
    (String chunk) => chunk.replaceAllMapped(
      srsSoundTagPattern,
      (Match m) => srsSoundButtonHtml(m.group(1)!),
    ),
  );
  return srsRewriteHtml(
    out,
    attribute: (String tag, String attr, String raw, String quote) {
      if (_mediaAttrs.contains(attr)) {
        if (!srsIsBareMediaName(raw)) return null;
        return srsEscapeHtml(_mediaUrl(urlPrefix, raw));
      }
      if (attr == 'style' && raw.contains(_cssUrlHint)) {
        final String css = srsDecodeEntities(raw);
        final String next = srsLocalizeCardCss(css, urlPrefix: urlPrefix);
        if (next == css) return null;
        return _escapeAttr(next, quote);
      }
      return null;
    },
    rawText: (String tag, String content) => tag == 'style'
        ? srsLocalizeCardCss(content, urlPrefix: urlPrefix)
        : null,
  );
}

final RegExp _cssUrlHint = RegExp('url', caseSensitive: false);

/// 改写过的 CSS 放回属性值：按原来的引号转义（不带引号的属性由扫描器补 `"`）。
String _escapeAttr(String value, String quote) {
  final String amp = value.replaceAll('&', '&amp;');
  return quote == "'"
      ? amp.replaceAll("'", '&#39;')
      : amp.replaceAll('"', '&quot;');
}

/// 卡片 CSS 里 `url(_font.woff2)` 这类媒体库引用的改写。
String srsLocalizeCardCss(String css, {required String urlPrefix}) =>
    css.replaceAllMapped(_cssUrl, (Match m) {
      final String value = m.group(2)!;
      if (!srsIsBareMediaName(value)) return m.group(0)!;
      return 'url("${_mediaUrl(urlPrefix, value)}")';
    });

/// [text]（卡面正文 / CSS / 字段值）引用的媒体库文件名：`[sound:]`、`src` / `poster`、CSS `url()`
/// 里的裸文件名，与 [srsLocalizeCardHtml] 改写的是同一批（远程刷卡据此先把媒体拉进缓存）。
Set<String> srsCardReferencedMedia(String text) {
  final Set<String> names = <String>{};
  void add(String raw) {
    if (srsIsBareMediaName(raw)) names.add(srsUnescapeMediaName(raw.trim()));
  }

  srsMapOutsideScripts(text, (String chunk) {
    for (final Match m in srsSoundTagPattern.allMatches(chunk)) {
      add(m.group(1)!);
    }
    for (final Match m in _srcAttr.allMatches(chunk)) {
      add(m.group(3) ?? m.group(4)!);
    }
    for (final Match m in _cssUrl.allMatches(chunk)) {
      add(m.group(2)!);
    }
    return chunk;
  });
  return names;
}

/// 拦截到的 URL 是不是卡面媒体请求；是则返回解码后的文件名，否则 null。
String? srsMediaNameFromUrl(Uri url) {
  if (url.host != kSrsMediaHost) return null;
  if (url.scheme != 'https' && url.scheme != kSrsMediaScheme) return null;
  final String path = url.path;
  if (!path.startsWith(kSrsMediaPath)) return null;
  final String rest = path.substring(kSrsMediaPath.length);
  if (rest.isEmpty) return null;
  try {
    return Uri.decodeComponent(rest);
  } on ArgumentError {
    // 不是合法的百分号编码：脚本相对外壳页请求的原名（`_100%.png`）浏览器原样发来，
    // 按原文当文件名（名字安全由媒体库的 isSafeName 把关）。
    return rest;
  }
}

/// 媒体文件的 Content-Type。
String srsMediaMimeType(String name) =>
    mimeTypeForFilePath(name, fallback: 'application/octet-stream');

/// 播放按钮的样式与点击委托（随卡面 HTML 一起注入；`--fushi-srs-accent` 由宿主给）。
const String kSrsCardMediaCss = '''
.fushi-srs-sound{display:inline-flex;align-items:center;justify-content:center;
width:32px;height:32px;margin:0 4px;padding:0;border:none;border-radius:16px;
vertical-align:middle;cursor:pointer;color:var(--fushi-srs-on-accent,#fff);
background:var(--fushi-srs-accent,#6750a4);}
.fushi-srs-sound:active{opacity:.7;}
''';

/// 播放按钮的点击委托（捕获阶段，不受卡片自己的脚本影响）。
///
/// 卡片模板脚本在手势之外合成的 `.click()`（`isTrusted` 为 false，例如模板在显示时把
/// 每颗音频按钮挨个点一遍来「自动播放」）在牌组关了自动播放时一律不放行——闸门
/// `window.__fushiSrsMediaBlocked` 由 srs_card_autoplay.dart 的自动播放闸门脚本定义；
/// 同一次用户点按里转手的合成点击（Lapis「点例句重播」）仍在手势窗口内，照常播放（#15）。
const String kSrsCardMediaScript =
    '''
(function(){
  if (window.__fushiSrsSound) return;
  window.__fushiSrsSound = true;
  document.addEventListener('click', function(e){
    var t = e.target;
    var b = t && t.closest ? t.closest('[data-sound]') : null;
    if (!b) return;
    e.preventDefault();
    e.stopPropagation();
    if (e.isTrusted !== true && typeof window.__fushiSrsMediaBlocked === 'function' &&
        window.__fushiSrsMediaBlocked()) return;
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('$kSrsPlaySoundHandler', b.getAttribute('data-sound'));
    }
  }, true);
})();
''';

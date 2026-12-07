/// 卡面文档所在的「源」：外壳、媒体、字体都挂在它下面（BUG-5618 / BUG-5640）。纯数据，
/// 与设计系统无关。
///
/// - 拦截 https 的平台（Android / Windows）：`https://srs.local`（[interceptHttps]）；
/// - 自定义 scheme 的平台（iOS / macOS）：`fushi-srs://srs.local`（[customScheme]）；
/// - Linux：本机回环服务上每个卡面自己的一段 `http://127.0.0.1:<端口>/<令牌>`
///   （[SrsCardOrigin.loopback]，见 `srs_card_loopback_server.dart`）。WPE 的 GStreamer 媒体管线
///   不从自定义 URI 协议取源（WebKit bug 146351），页面自己的 `<audio>` / `<video>` 在
///   `fushi-srs://` 上放不出来；回环 http 走 WebKit 正常的网络层，媒体与 Range 都照常。
///
/// 卡面的供给代码（外壳、媒体、字体、Service Worker 拒供）只认「规范地址」
/// `https://srs.local/…`：各平台的页面地址先经 [canonical] 换成它，供给逻辑五端一份。
library;

import 'package:meta/meta.dart';

import 'package:fushi/src/srs/kanji_strokes.dart' show kKanjiVgUrlPath;
import 'package:fushi/src/srs/srs_card_appearance.dart' show kSrsFontPath;
import 'package:fushi/src/srs/srs_card_media.dart';

@immutable
class SrsCardOrigin {
  const SrsCardOrigin._(this.root, {required this.isCustomScheme});

  /// Android / Windows：WebView 拦 `https://srs.local/` 的请求。
  static const SrsCardOrigin interceptHttps = SrsCardOrigin._(
    'https://$kSrsMediaHost',
    isCustomScheme: false,
  );

  /// iOS / macOS：WKWebView 的自定义 scheme 处理器。
  static const SrsCardOrigin customScheme = SrsCardOrigin._(
    '$kSrsMediaScheme://$kSrsMediaHost',
    isCustomScheme: true,
  );

  /// Linux：回环服务上 [token] 那一段（[port] 是服务端口）。
  factory SrsCardOrigin.loopback({required int port, required String token}) =>
      SrsCardOrigin._('http://127.0.0.1:$port/$token', isCustomScheme: false);

  /// 源的根，不带结尾斜杠。
  final String root;

  /// 是否经 WebView 的自定义 scheme 供给（要登记 `resourceCustomSchemes`）。
  final bool isCustomScheme;

  /// 媒体 URL 前缀（以 `/` 结尾）。外壳就挂在它上面（BUG-5618）。
  String get mediaPrefix => '$root$kSrsMediaPath';

  /// 外壳页地址：媒体前缀本身。
  String get shellUrl => mediaPrefix;

  /// 笔顺数据（KanjiVG）的 URL 前缀（以 `/` 结尾，后接 KanjiVG 文件名）：与媒体、字体同在本源
  /// 之下，Linux 回环源上同样经 [canonical] 交给供给逻辑（`srsKanjiVgCharFromUrl`）。
  String get kanjiVgBase => '$root$kKanjiVgUrlPath';

  /// 字体文件 → 本源下的 URL（路径整段 percent-encode）。
  String fontUrl(String path) =>
      '$root$kSrsFontPath${Uri.encodeComponent(path)}';

  /// [url] 若在本源之下，换成规范地址 `https://srs.local` + 本源之后的路径 / 查询 / 片段；
  /// 否则 null。
  Uri? canonical(Uri url) {
    final String? rest = _rest(url.toString());
    return rest == null ? null : Uri.parse('https://$kSrsMediaHost$rest');
  }

  /// 字符串版 [canonical]：页面交来的地址（点图的 `img.src` 等）若在本源之下就换成规范地址，
  /// 否则原样返回。
  String canonicalString(String url) {
    final String? rest = _rest(url);
    return rest == null ? url : 'https://$kSrsMediaHost$rest';
  }

  /// [url] 是不是本源的外壳页（fragment 不论，见 [srsIsCardShellUrl]）。
  bool isShellUrl(Uri url) {
    final Uri? c = canonical(url);
    return c != null && srsIsCardShellUrl(c);
  }

  String? _rest(String url) {
    if (url.length <= root.length || !url.startsWith(root)) return null;
    final String rest = url.substring(root.length);
    final String first = rest[0];
    return first == '/' || first == '?' || first == '#' ? rest : null;
  }

  @override
  bool operator ==(Object other) =>
      other is SrsCardOrigin &&
      other.root == root &&
      other.isCustomScheme == isCustomScheme;

  @override
  int get hashCode => Object.hash(root, isCustomScheme);

  @override
  String toString() => 'SrsCardOrigin($root)';
}

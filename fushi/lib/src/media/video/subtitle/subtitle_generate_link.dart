// 「在 Fushi 中生成字幕」深链的纯解析（无 Flutter 依赖）：平台层 incoming_fushi_link.dart
// 的链接分类也用它，不必为了判一个 host 把播放页 / 数据库拉进平台层的 import 图。

import 'package:fushi_cli/fushi_cli.dart' show isHttpUrl;
import 'package:meta/meta.dart' show immutable;

/// 播放页的一次性启动任务：页面就绪（这一集能跑字幕生成管线）后打开字幕工作台、开始拉
/// 整集音频，拉好后停在预填好的「生成字幕」面板上，由用户点开始。
///
/// 放在这个纯数据文件而不是落地流程 `subtitle_generate_link_launch.dart` 里：播放页只要这个
/// 类型，落地流程却要读 AppModel、push 播放页；播放页 import 落地流程会把它拖进 AppModel 的
/// import 环（import_cycle_guard_test）。
@immutable
class VideoSubtitleGenerateLaunch {
  const VideoSubtitleGenerateLaunch({this.subtitleLanguage});

  /// 用户在网页上正看着的字幕轨语言（[SubtitleGenerateLink.subtitleLanguage]）：播放页这一程
  /// 的默认字幕语言按它挑，选中的那条随即成为 AI 校对的参考轨。null = 照常按偏好。
  final String? subtitleLanguage;
}

/// 浏览器扩展播放器菜单「在 Fushi 中生成字幕」（拍板台 Cw5paA2akm）交给 app 的深链：
/// `fushi://subtitles/generate?url=<观看页>&lang=<字幕轨语言>&title=<页面标题>`。
///
/// app 收到后把这一集落成流媒体书、打开播放页，页面就绪后直接打开字幕工作台、开始拉整集
/// 音频，拉好后停在预填好的「生成字幕」面板上（`subtitle_generate_link_launch.dart`）。
///
/// 链接可以由任意网页构造，三个参数都是不可信数据：
/// - [pageUrl] 只认 http(s)（与播放 / 导入同一判据 [isHttpUrl]）；不是就整条不认。
/// - [subtitleLanguage] 只认语言标签形状（[subtitleGenerateLinkLanguage]），用来让播放页
///   默认选中用户在网页上正看着的那条字幕（它随即成为 AI 校对的参考轨）；认不出就丢掉。
/// - [title] 只当新书的书名候选，截断、压空白。
///
/// JS 侧的生成端是 `tools/browser-extension/player-controls.js` 的
/// `generateSubtitlesLink`，两边的格式由 `subtitle_generate_link_test.dart` 钉在一起。
///
/// 各平台送达后都汇到 main.dart 的 `handleIncomingUrl`：Android 走 manifest 里
/// host=subtitles 的 VIEW intent-filter；iOS 走 url_events；macOS 走
/// `fushiRoutedUrlHosts`；Windows / Linux 走协议注册的 argv（冷启动）与单实例转交（热启动）。
final class SubtitleGenerateLink {
  const SubtitleGenerateLink({
    required this.pageUrl,
    this.subtitleLanguage,
    this.title = '',
  });

  static const String host = 'subtitles';

  /// `fushi://subtitles/<动作>` 里的动作段。目前只有「生成」。
  static const String generatePath = '/generate';

  /// 书名候选的长度上限（页面标题是不可信数据）。
  static const int maxTitleLength = 200;

  /// 观看页地址（http(s)）。
  final String pageUrl;

  /// 用户在网页上正看着的字幕轨语言（BCP-47 形状）；没有 / 认不出为 null。
  final String? subtitleLanguage;

  /// 页面标题（已截断、压空白；可能为空）。
  final String title;

  /// 不是这条深链（scheme / host / 动作不符）或观看页地址不是 http(s) 时回 null。
  static SubtitleGenerateLink? tryParse(String? url) {
    if (url == null) return null;
    final Uri? uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    if (uri.scheme.toLowerCase() != 'fushi') return null;
    if (uri.host.toLowerCase() != host) return null;
    if (uri.path.toLowerCase() != generatePath) return null;
    final String page = (uri.queryParameters['url'] ?? '').trim();
    if (!isHttpUrl(page)) return null;
    return SubtitleGenerateLink(
      pageUrl: page,
      subtitleLanguage: subtitleGenerateLinkLanguage(
        uri.queryParameters['lang'],
      ),
      title: _cleanTitle(uri.queryParameters['title']),
    );
  }

  /// 生成这条深链（测试与 app 内复用；扩展侧格式与它逐字一致）。
  String toUrl() => Uri(
    scheme: 'fushi',
    host: host,
    path: generatePath,
    queryParameters: <String, String>{
      'url': pageUrl,
      'lang': ?subtitleLanguage,
      if (title.isNotEmpty) 'title': title,
    },
  ).toString();

  @override
  bool operator ==(Object other) =>
      other is SubtitleGenerateLink &&
      other.pageUrl == pageUrl &&
      other.subtitleLanguage == subtitleLanguage &&
      other.title == title;

  @override
  int get hashCode => Object.hash(pageUrl, subtitleLanguage, title);

  @override
  String toString() =>
      'SubtitleGenerateLink($pageUrl, lang: $subtitleLanguage, title: $title)';
}

final RegExp _languageTag = RegExp(r'^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$');

/// 深链里的字幕轨语言 → 语言标签（`ja` / `en-US` / `zh-Hans`）；不是语言标签形状（站点
/// 显示名「English [CC]」、空串、超长）回 null。下划线按连字符认（部分站点写 `zh_CN`）。
String? subtitleGenerateLinkLanguage(String? raw) {
  if (raw == null) return null;
  final String tag = raw.trim().replaceAll('_', '-');
  if (tag.isEmpty || tag.length > 35) return null;
  return _languageTag.hasMatch(tag) ? tag : null;
}

String _cleanTitle(String? raw) {
  if (raw == null) return '';
  final String collapsed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  return collapsed.length <= SubtitleGenerateLink.maxTitleLength
      ? collapsed
      : collapsed.substring(0, SubtitleGenerateLink.maxTitleLength).trimRight();
}

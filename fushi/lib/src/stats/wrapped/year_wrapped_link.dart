// 年度总结深链的纯解析（无 Flutter 依赖）：平台层 incoming_fushi_link.dart 的链接
// 分类也用它，不必为了判一个 host 把统计 / 数据库拉进平台层的 import 图。

/// 官网年度总结页（fushi.moe/wrapped）「用 Fushi 打开」的深链：
/// `fushi://wrapped?year=<年份>&return=<官网页地址>`。
///
/// app 收到后在本机汇总这一年（`year_wrapped_handoff.dart`），把载荷放进 [returnUri]
/// 的 `#d=` 片段再用浏览器打开——片段不随请求发给服务器，数据只在用户自己的浏览器里解开。
///
/// [returnUri] 只认白名单（[yearWrappedReturnAllowed]）：别的网页也能构造这条链接，
/// 不在白名单里就回落到官网正式地址，学习数据不会被送到任意网站。
///
/// 各平台送达后都汇到 main.dart 的 `handleIncomingUrl`：Android 走 manifest 里
/// host=wrapped 的 VIEW intent-filter；iOS 走 url_events；macOS 走
/// `fushiRoutedUrlHosts`；Windows / Linux 走协议注册的 argv（冷启动）与单实例转交（热启动）。
final class YearWrappedLink {
  const YearWrappedLink({required this.year, required this.returnUri});

  static const String host = 'wrapped';

  /// 官网正式地址：没带 / 带了不认的 `return` 时回这里。
  static final Uri defaultReturn = Uri.parse('https://fushi.moe/wrapped/');

  /// 要汇总的年份（缺省 = 今年）。
  final int year;

  /// 汇总完要打开的官网页（已过白名单，不带 query / 片段）。
  final Uri returnUri;

  /// 不是年度总结深链（scheme / host 不符）回 null；年份 / 回跳地址不合法时取缺省。
  static YearWrappedLink? tryParse(String? url, {DateTime? now}) {
    if (url == null) return null;
    final Uri? uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    if (uri.scheme.toLowerCase() != 'fushi') return null;
    if (uri.host.toLowerCase() != host) return null;
    final int thisYear = (now ?? DateTime.now()).year;
    final int? year = int.tryParse(uri.queryParameters['year'] ?? '');
    final Uri? back = Uri.tryParse(uri.queryParameters['return'] ?? '');
    return YearWrappedLink(
      year: year != null && year >= 2000 && year <= thisYear ? year : thisYear,
      returnUri: back != null && yearWrappedReturnAllowed(back)
          ? Uri(
              scheme: back.scheme,
              host: back.host,
              port: back.hasPort ? back.port : null,
              path: back.path,
            )
          : defaultReturn,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is YearWrappedLink &&
      other.year == year &&
      other.returnUri == returnUri;

  @override
  int get hashCode => Object.hash(year, returnUri);

  @override
  String toString() => 'YearWrappedLink($year, $returnUri)';
}

/// 回跳地址白名单：官网正式域名、GitHub Pages 镜像的 `wrapped/` 页，以及本机回环地址
/// （官网本地开发预览）。用户名 / 密码段一律不认。
bool yearWrappedReturnAllowed(Uri uri) {
  if (uri.userInfo.isNotEmpty) return false;
  final String host = uri.host.toLowerCase();
  final String path = uri.path;
  bool under(String prefix) =>
      path == prefix.substring(0, prefix.length - 1) || path.startsWith(prefix);
  switch (uri.scheme.toLowerCase()) {
    case 'https':
      if (uri.hasPort && uri.port != 443) return false;
      if (host == 'fushi.moe') return under('/wrapped/');
      if (host == 'hajisensai.github.io') return under('/fushi.moe/wrapped/');
      return false;
    case 'http':
      if (host != '127.0.0.1' &&
          host != 'localhost' &&
          host != '[::1]' &&
          host != '::1') {
        return false;
      }
      return path.endsWith('/wrapped/') || path.endsWith('/wrapped');
  }
  return false;
}

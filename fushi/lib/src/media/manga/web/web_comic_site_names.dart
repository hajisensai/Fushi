/// 网页漫画站点的显示名：host 模式（`*.` 前缀 = 含子域）→ 名称。
///
/// 站点规则表 `assets/web_comic/site_rules.json`（取图接口、扫图脚本）只随非 iOS 的包走
/// （`pubspec.yaml` 的 `platforms:`，docs/agent/ios-store-split.md）；iOS 仍要给备份 / 同步带来的
/// 存量条目显示来源名，所以名称单独留一份。与规则表的一致性由
/// `test/media/manga/web/web_comic_site_names_test.dart` 守。
const Map<String, String> kWebComicSiteNames = <String, String>{
  'mangadex.org': 'MangaDex',
  'komiic.com': 'Komiic',
  '*.komiic.com': 'Komiic',
  'www.webtoons.com': 'WEBTOON',
  'm.webtoons.com': 'WEBTOON',
  'mangacopy.com': '拷贝漫画',
  'www.mangacopy.com': '拷贝漫画',
  '*.copymanga.tv': '拷贝漫画',
  '*.copymanga.site': '拷贝漫画',
  'hitomi.la': 'Hitomi',
};

/// [host] 对应的站点显示名；不认识时为 null。
String? webComicSiteNameOf(String host) {
  final String lower = host.toLowerCase();
  for (final MapEntry<String, String> entry in kWebComicSiteNames.entries) {
    final String pattern = entry.key;
    if (!pattern.startsWith('*.')) {
      if (lower == pattern) return entry.value;
      continue;
    }
    final String base = pattern.substring(2);
    if (lower == base || lower.endsWith('.$base')) return entry.value;
  }
  return null;
}

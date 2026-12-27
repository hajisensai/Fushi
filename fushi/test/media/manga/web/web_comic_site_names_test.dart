import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/web/web_comic_runtime_adapter.dart';
import 'package:fushi/src/media/manga/web/web_comic_site_names.dart';
import 'package:fushi/src/media/manga/web/web_comic_site_rule.dart';
import 'package:fushi/src/platform/host_platform.dart';

void main() {
  test('显示名表与站点规则表的 hosts / name 一致', () {
    final WebComicRuleSet rules = WebComicRuleSet.parse(
      File('assets/web_comic/site_rules.json').readAsStringSync(),
    );
    expect(kWebComicSiteNames, <String, String>{
      for (final WebComicSiteRule rule in rules.rules)
        for (final String host in rule.hosts) host: rule.name,
    });
  });

  test('子域与大小写', () {
    expect(webComicSiteNameOf('MangaDex.org'), 'MangaDex');
    expect(webComicSiteNameOf('www.copymanga.tv'), '拷贝漫画');
    expect(webComicSiteNameOf('evilmangadex.org'), isNull);
  });

  test('iOS 上不读规则表（没随包），来源名照常显示', () async {
    debugHostPlatformOverride = HostPlatform.ios;
    addTearDown(() => debugHostPlatformOverride = null);
    final WebComicLibraryAdapter adapter = WebComicLibraryAdapter(
      adFilterEnabled: () => false,
      rules: () => fail('iOS 上没有这份资产'),
    );
    OnlineMangaLibraryEntry entry(String url) => OnlineMangaLibraryEntry(
      runtime: OnlineMangaRuntimeKind.web,
      extensionPackage: 'web',
      sourceId: Uri.parse(url).host,
      series: OnlineMangaSeries(
        key: url,
        title: 'x',
        raw: <String, Object?>{'url': url},
      ),
      chapters: const <OnlineMangaChapter>[],
    );
    expect(
      await adapter.sourceLabel(entry('https://mangadex.org/chapter/1')),
      'MangaDex',
    );
    expect(
      await adapter.sourceLabel(entry('https://example.com/1')),
      'example.com',
    );
  });
}

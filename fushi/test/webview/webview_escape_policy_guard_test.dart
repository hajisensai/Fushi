// tests-for-changes: fushi/lib/**
// 外部 PR #4689（BUG-6140 / 5636 / 5637）：EPUB 阅读器、LNReader 插件运行时、app 内浏览器各自判
// 「这次请求有没有用户操作撑腰」，口径不一；第四处 WebView 照抄其中一份或干脆不判。判据已收进
// `lib/src/webview/webview_escape_policy.dart`（单一实现）。本守卫盘点 `fushi/lib` 里每个
// WebView：
//
// * 每个构造 `InAppWebView(` / `HeadlessInAppWebView(` 的文件都必须在 [_surfaces] 登记内容来源
//   （新 WebView 不登记就红：先回答「页面是谁写的」）；
// * 不可信内容（[_Content.untrusted]）：必须接 `onCreateWindow` 且只经 `declineWebViewNewWindow`
//   应答；所在库里凡有拉起外部应用的出口，都必须经 `webViewMayEscape` 判（已知例外只减不增，
//   见 [_ungatedExternalOpens]）；
// * 用户浏览的网页（[_Content.web]）：接了新窗口（`onCreateWindow` / `supportMultipleWindows:
//   true`）就必须经 `webBrowserNewWindowVerdict`（网站设置 + 弹窗拦截）或 decline 应答，建登录
//   窗口的宿主除外；
// * 全库：不许字面量 `javaScriptCanOpenWindowsAutomatically: true`（取
//   `webViewJavaScriptCanOpenWindowsAutomatically`）；平台的 `hasGesture` 只许原样传进判据
//   （`hasGesture: x.hasGesture`），不许就地另写一份判断。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_mask.dart';

/// WebView 显示 / 执行的内容是谁写的。
enum _Content {
  /// 只有 app 自己生成的 HTML / 脚本（预览、离屏渲染、预热、歌词、漫画外壳）。
  hostOwned,

  /// 第三方内容，用户并没有「去浏览它」：书、插件、卡片模板、词典、牌组字段、无头抓取的站点。
  untrusted,

  /// 用户主动浏览的网页（浏览器、网页播放器、登录 / 人机验证页）。
  web,
}

typedef _Surface = ({_Content content, String why, bool createsLoginWindows});

_Surface _host(String why) =>
    (content: _Content.hostOwned, why: why, createsLoginWindows: false);
_Surface _untrusted(String why) =>
    (content: _Content.untrusted, why: why, createsLoginWindows: false);
_Surface _web(String why, {bool createsLoginWindows = false}) =>
    (content: _Content.web, why: why, createsLoginWindows: createsLoginWindows);

/// 登记表：`fushi/` 下的相对路径 → 内容来源。
final Map<String, _Surface> _surfaces = <String, _Surface>{
  'lib/main.dart': _host('启动预热 about:blank'),
  'lib/src/anki/anki_field_value_view.dart': _untrusted('导入牌组的字段 HTML'),
  'lib/src/anki/anki_video_template_page.dart': _host('自家视频卡模板预览，JS 关闭'),
  'lib/src/anki/lapis_style_editor_page.dart': _host('自家 Lapis 样式预览'),
  'lib/src/media/audiobook/audiobook_clip_webview_render.dart': _host(
    '有声书片段离屏渲染（自家 HTML）',
  ),
  'lib/src/media/discovery/download_gateway_challenge_page.dart': _web(
    '下载站人机验证页',
  ),
  'lib/src/media/manga/cookie/cloudflare_challenge_page.dart': _web(
    'Cloudflare 验证页',
  ),
  'lib/src/media/manga/mihon/mihon_web_login_page.dart': _web('Mihon 源登录页'),
  'lib/src/media/manga/reader/manga_fushi_page.dart': _host(
    '漫画阅读器外壳（自家 HTML + 图片）',
  ),
  'lib/src/media/manga/web/web_comic_scanner.dart': _untrusted('无头抓取任意漫画站'),
  'lib/src/media/music/apple_music/apple_music_web_bridge.dart': _web(
    'Apple Music 网页播放器（无头）；与登录页共用设置：authorize() 的 Apple ID 登录弹窗'
    '要自动开窗，由登录页建窗口承接',
    createsLoginWindows: true,
  ),
  'lib/src/media/music/apple_music/apple_music_web_login_page.dart': _web(
    'Apple 登录页',
    createsLoginWindows: true,
  ),
  'lib/src/media/novel/online/lnreader_runtime.dart': _untrusted(
    'LNReader 插件（任意第三方 JS）',
  ),
  'lib/src/media/novel/web/web_novel_page_fetcher.dart': _untrusted(
    '无头抓取任意小说站',
  ),
  'lib/src/media/video/web_video_session.dart': _web('网页视频播放页'),
  'lib/src/pages/implementations/dict_style_preview.dart': _host('词典样式预览'),
  'lib/src/pages/implementations/dictionary_popup_webview.dart': _untrusted(
    '导入词典的条目 HTML',
  ),
  'lib/src/pages/implementations/music/music_plugin_login.dart': _web(
    '音乐插件登录页',
  ),
  'lib/src/pages/implementations/reader_fushi/lyrics.part.dart': _host(
    '歌词覆盖层（自家 HTML）',
  ),
  'lib/src/pages/implementations/reader_fushi/webview.part.dart': _untrusted(
    'EPUB 正文（书内脚本）',
  ),
  'lib/src/pages/implementations/srs/srs_card_face.dart': _untrusted(
    '导入的卡片模板脚本',
  ),
  'lib/src/web_browser/tab_view/web_browser_tab_view.dart': _web('app 内浏览器标签页'),
};

/// 不可信内容所在库里还没经 `webViewMayEscape` 的外部打开出口（只减不增）。每条写明缺口与去向。
const Map<String, String> _ungatedExternalOpens = <String, String>{
  'lib/src/pages/implementations/dictionary_popup_webview.dart':
      '词典弹窗的 openLink 是公开 handler（popup.js 点击链接）。要收口需给弹窗装能力闭包、'
      'openLink 走 activation 门——见 PR #4689 接手 PR 的未完成项。',
};

/// 拉起外部应用的出口。
final RegExp _externalOpenSink = RegExp(
  r'\b(launchUrl|launchUrlString|openDictionaryExternalLink)\(',
);

final RegExp _webViewCtor = RegExp(r'\b(Headless)?InAppWebView\(');

String _rel(String path) => path.replaceAll(r'\', '/');

/// [file] 所在库的全部文件（主文件 + 各 part）的注释掩码文本。
String _librarySource(SourceFile file) {
  String owner = file.path;
  final RegExpMatch? partOf = RegExp(
    r"^part of '([^']+)';",
    multiLine: true,
  ).firstMatch(file.masked);
  if (partOf != null) {
    owner = File(
      '${File(file.path).parent.path}/${partOf.group(1)}',
    ).absolute.path;
  }
  final File ownerFile = File(owner);
  final String ownerText = maskComments(ownerFile.readAsStringSync());
  final StringBuffer out = StringBuffer(ownerText);
  for (final RegExpMatch m in RegExp(
    r"^part '([^']+)';",
    multiLine: true,
  ).allMatches(ownerText)) {
    out.writeln(
      maskComments(
        File('${ownerFile.parent.path}/${m.group(1)}').readAsStringSync(),
      ),
    );
  }
  return out.toString();
}

void main() {
  final List<SourceFile> sources = dartSourcesUnder('lib');

  test('fushi/lib 里每个 WebView 都登记了内容来源（新 WebView 先登记再接判据）', () {
    final Set<String> found = <String>{
      for (final SourceFile f in sources)
        if (_webViewCtor.hasMatch(f.masked)) _rel(f.path),
    };
    expect(found, isNotEmpty, reason: '应能找到 WebView');
    expect(
      found.difference(_surfaces.keys.toSet()).toList()..sort(),
      isEmpty,
      reason:
          '新 WebView 没登记：在 _surfaces 写明内容来源；显示不可信内容的必须接 '
          'onCreateWindow → declineWebViewNewWindow，拉起外部应用经 webViewMayEscape',
    );
    expect(
      _surfaces.keys.toSet().difference(found).toList()..sort(),
      isEmpty,
      reason: '登记表里有已经不再构造 WebView 的文件：删掉那条',
    );
  });

  test('不可信内容：不开新窗口只经 decline，拉起外部应用只经单一判据', () {
    final List<String> offenders = <String>[];
    for (final MapEntry<String, _Surface> e in _surfaces.entries) {
      if (e.value.content != _Content.untrusted) continue;
      final SourceFile file = sources.firstWhere(
        (SourceFile f) => _rel(f.path) == e.key,
      );
      final String code = file.masked;
      if (!code.contains('onCreateWindow:')) {
        offenders.add('${e.key}: no onCreateWindow (${e.value.why})');
      } else if (!code.contains('declineWebViewNewWindow(')) {
        offenders.add('${e.key}: onCreateWindow does not decline');
      }
      final String library = _librarySource(file);
      if (_externalOpenSink.hasMatch(library) &&
          !library.contains('webViewMayEscape(') &&
          !_ungatedExternalOpens.containsKey(e.key)) {
        offenders.add('${e.key}: opens external apps without webViewMayEscape');
      }
    }
    expect(offenders, isEmpty);
  });

  test('已知例外只减不增：例外里的文件确实还有未收口的出口', () {
    for (final String path in _ungatedExternalOpens.keys) {
      expect(_surfaces[path]?.content, _Content.untrusted, reason: path);
      final SourceFile file = sources.firstWhere(
        (SourceFile f) => _rel(f.path) == path,
      );
      final String library = _librarySource(file);
      expect(
        _externalOpenSink.hasMatch(library) &&
            !library.contains('webViewMayEscape('),
        isTrue,
        reason: '$path 已经收口：从 _ungatedExternalOpens 删掉这条',
      );
    }
  });

  test('网页：接了新窗口就经网站设置 + 弹窗拦截判（或 decline），登录窗口宿主除外', () {
    final List<String> offenders = <String>[];
    for (final MapEntry<String, _Surface> e in _surfaces.entries) {
      if (e.value.content != _Content.web) continue;
      final String code = sources
          .firstWhere((SourceFile f) => _rel(f.path) == e.key)
          .masked;
      final bool multiWindow = code.contains('supportMultipleWindows: true');
      final bool handles = code.contains('onCreateWindow:');
      if (multiWindow && !handles) {
        offenders.add(
          '${e.key}: supportMultipleWindows without onCreateWindow',
        );
      }
      if (!handles || e.value.createsLoginWindows) continue;
      if (!code.contains('webBrowserNewWindowVerdict(') &&
          !code.contains('declineWebViewNewWindow(')) {
        offenders.add('${e.key}: onCreateWindow bypasses the popup policy');
      }
    }
    expect(offenders, isEmpty);
  });

  test('全库：不字面量放开自动开窗；hasGesture 只原样交给判据', () {
    final List<String> offenders = <String>[];
    for (final SourceFile f in sources) {
      final String rel = _rel(f.path);
      final String code = f.masked;
      if (code.contains('javaScriptCanOpenWindowsAutomatically: true') &&
          _surfaces[rel]?.createsLoginWindows != true) {
        offenders.add('$rel: javaScriptCanOpenWindowsAutomatically: true');
      }
      if (rel == 'lib/src/webview/webview_escape_policy.dart') continue;
      final int reads = RegExp(r'\.hasGesture\b').allMatches(code).length;
      final int passed = RegExp(
        r'hasGesture:\s*\w+\.hasGesture\b',
      ).allMatches(code).length;
      if (reads != passed) {
        offenders.add(
          '$rel: reads .hasGesture outside a call into the escape policy',
        );
      }
      if (RegExp(
        r'(!\s*hasGesture\b|\bhasGesture\s*(==|!=|\?\?|&&|\|\||\?))',
      ).hasMatch(code)) {
        offenders.add('$rel: judges hasGesture itself instead of the policy');
      }
    }
    expect(offenders, isEmpty);
  });
}

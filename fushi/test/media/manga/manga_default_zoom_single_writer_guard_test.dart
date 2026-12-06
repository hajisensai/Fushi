// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:test/test.dart';

/// BUG-2782：「默认缩放」偏好（`manga_zoom_percent`）只能由设置项写。
///
/// 此前漫画页把捏合 / Ctrl+滚轮 / 双击 / 右键 ± 的会话缩放回写进这个偏好，
/// 笔记本触控板随手一捏就把 110% 钉成以后每本漫画的起始缩放，「适应屏幕」
/// 装不下整页（16:10 屏上下被裁）。守卫扫整棵 `lib/`：调用方只允许设置 schema。
void main() {
  test('setMangaZoomPercent 只由设置 schema 调用', () {
    final Directory lib = Directory('lib');
    expect(lib.existsSync(), isTrue, reason: '须在 fushi/ 下运行');
    const Set<String> allowed = <String>{
      'lib/src/settings/settings_schema_manga.dart',
      // 定义与转发本身。
      'lib/src/models/app_model.dart',
      'lib/src/models/preferences_repository.dart',
    };
    final RegExp call = RegExp(r'setMangaZoomPercent\b');
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final FileSystemEntity entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      scanned++;
      final String path = entity.path.replaceAll(r'\', '/');
      if (allowed.contains(path)) continue;
      if (call.hasMatch(entity.readAsStringSync())) offenders.add(path);
    }
    expect(scanned, greaterThan(100), reason: '扫描面不能是空的');
    expect(offenders, isEmpty);
  });

  // 页内 JS 消息归 MangaWebViewBridge（L4 第三轮）：handler 只解码、夹范围，交页面的
  // webViewHostZoomReported 改会话倍率。
  String bridgeHandler() {
    final String bridge = File(
      'lib/src/media/manga/reader/page/manga_webview_bridge.dart',
    ).readAsStringSync();
    final int handler = bridge.indexOf("handlerName: 'onMangaZoomChanged'");
    expect(handler, greaterThan(0));
    final int next = bridge.indexOf('addJavaScriptHandler(', handler);
    return bridge.substring(handler, next);
  }

  String settingsSource() => File(
    'lib/src/media/manga/reader/page/manga_reader_settings_controller.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  String hostZoomBody() {
    final String page = File(
      'lib/src/media/manga/reader/manga_fushi_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final int start = page.indexOf(
      'void webViewHostZoomReported(int percent) {',
    );
    expect(start, greaterThan(0));
    return page.substring(start, page.indexOf('\n  }', start));
  }

  test('漫画页的缩放回调不再持久化', () {
    final String handler = bridgeHandler();
    expect(handler, contains('_host.webViewHostZoomReported('));
    final String body = hostZoomBody();
    // 会话倍率归 MangaReaderSettingsController（L4 第三轮 2/2）：页面只转交。
    expect(body, contains('_settings.noteZoomReported(percent)'));
    final String note = settingsSource().substring(
      settingsSource().indexOf('bool noteZoomReported(int percent) {'),
    );
    expect(
      note.substring(0, note.indexOf('\n  }')),
      contains('_zoomPercent = percent'),
    );
    for (final String code in <String>[handler, body, note]) {
      expect(code, isNot(contains('Persist')));
      expect(code, isNot(contains('setMangaZoomPercent')));
    }
  });

  test('漫画页的缩放回调在 release 下不重建整个阅读页（manga-14）', () {
    // 捏合 / Ctrl+滚轮每一步都会回报一次倍率；会话倍率在 release 下没有 build
    // 消费者（右键菜单打开时现读、窗口文档重建时才取），每步 setState 只是白白
    // 重建整页。唯一的 build 消费者是 debug 命中胶囊，所以 setState 只能挂在
    // kDebugMode 后面。
    expect(bridgeHandler(), isNot(contains('setState(')));
    expect(bridgeHandler(), isNot(contains('webViewHostChanged(')));
    final String body = hostZoomBody();
    final Iterable<RegExpMatch> rebuilds = RegExp(
      r'setState\(',
    ).allMatches(body);
    for (final RegExpMatch rebuild in rebuilds) {
      final int lineStart = body.lastIndexOf('\n', rebuild.start) + 1;
      expect(
        body.substring(lineStart, rebuild.start),
        contains('kDebugMode'),
        reason: '缩放回调里的 setState 必须只在 debug 下发生',
      );
    }
    expect(body, isNot(contains('setState(() => _zoomPercent')));
  });

  test('改无关阅读设置不把会话缩放跳回默认值', () {
    // 设置重应用归 MangaReaderSettingsController（L4 第三轮 2/2）。
    final String page = settingsSource();
    final RegExp reset = RegExp(
      r'if \(resetSessionZoom\) _zoomPercent = restZoomPercent;',
    );
    expect(reset.allMatches(page), hasLength(1));
    // 复位只挂在 resetSessionZoom 判据后面（正则本身就钉住了这个 if）。
    final int at = page.indexOf(reset);
    // 复位值读的是**新**设置的默认缩放：先换偏好，再复位。
    expect(page.indexOf('_preferences = prefs;'), lessThan(at));
    expect(
      page,
      contains(
        'int get restZoomPercent =>\n'
        '      _preferences.zoomStart.clamp(kMangaZoomMinPercent, kMangaZoomMaxPercent);',
      ),
    );
    // BUG-2845：改缩放方式（选「适应屏幕」）也要把会话缩放回到默认值。
    final int decl = page.indexOf('final bool resetSessionZoom =');
    expect(decl, greaterThan(0));
    final String condition = page.substring(decl, page.indexOf(';', decl));
    expect(condition, contains('prefs.zoomStart != _preferences.zoomStart'));
    expect(condition, contains('prefs.scaleType != _preferences.scaleType'));
  });
}

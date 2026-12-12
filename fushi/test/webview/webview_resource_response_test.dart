// tests-for-changes: fushi/lib/**
// BUG-5671 / 反馈 np_2kWQxw0：Android 上 `shouldInterceptRequest` 的 Dart 回包在主线程被
// `StandardMessageCodec` 整块解码成 Java byte[]，1–14 MB 的页图 / 插图 / 整章 HTML 撑爆
// 256 MB 堆。大响应体必须落盘交接（只回路径），且 lib/ 里所有拦截响应都经
// `webview_resource_response.dart` 构造。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/webview/webview_resource_response.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

const String _helperPath = 'lib/src/webview/webview_resource_response.dart';
const String _androidJava =
    '../third_party/flutter_inappwebview_android/android/src/main/java/com/'
    'pichillilorenzo/flutter_inappwebview_android';

Uint8List _bytes(int length) =>
    Uint8List.fromList(List<int>.generate(length, (int i) => i & 0xff));

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('webview_body_');
    debugResetWebViewBodySpill();
    debugWebViewBodySpillDirectory = () async =>
        Directory('${temp.path}${Platform.pathSeparator}fushi_webview_body');
  });

  tearDown(() {
    debugWebViewBodySpillOverride = null;
    debugWebViewBodySpillDirectory = null;
    debugResetWebViewBodySpill();
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶发占用，留给系统临时目录清理。
    }
  });

  group('落盘交接关闭（非 Android）', () {
    test('大响应体照旧放进 data，参数原样透传', () async {
      debugWebViewBodySpillOverride = false;
      final Uint8List data = _bytes(kWebViewBodySpillThreshold * 2);
      final WebResourceResponse r = await webViewResponse(
        contentType: 'image/jpeg',
        contentEncoding: null,
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: const <String, String>{'Cache-Control': 'max-age=3600'},
        data: data,
      );
      expect(r, isNot(isA<WebViewFileBodyResponse>()));
      expect(r.data, same(data));
      expect(r.contentType, 'image/jpeg');
      expect(r.contentEncoding, isNull);
      expect(r.statusCode, 200);
      expect(r.reasonPhrase, 'OK');
      expect(r.headers, <String, String>{'Cache-Control': 'max-age=3600'});
    });

    test('原样文件读出字节', () async {
      debugWebViewBodySpillOverride = false;
      final File f = File('${temp.path}${Platform.pathSeparator}page.png')
        ..writeAsBytesSync(_bytes(1000));
      final WebResourceResponse r = await webViewFileResponse(
        f,
        contentType: 'image/png',
        statusCode: 200,
        reasonPhrase: 'OK',
      );
      expect(r, isNot(isA<WebViewFileBodyResponse>()));
      expect(r.data, _bytes(1000));
    });
  });

  group('落盘交接开启（Android）', () {
    test('达到阈值的响应体写成一次性文件，回包只带路径', () async {
      debugWebViewBodySpillOverride = true;
      final Uint8List data = _bytes(kWebViewBodySpillThreshold);
      final WebResourceResponse r = await webViewResponse(
        contentType: 'text/html',
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: const <String, String>{'Cache-Control': 'no-cache'},
        data: data,
      );
      expect(r, isA<WebViewFileBodyResponse>());
      final WebViewFileBodyResponse file = r as WebViewFileBodyResponse;
      expect(file.deleteAfterOpen, isTrue);
      expect(File(file.bodyFile).readAsBytesSync(), data);
      expect(File(file.bodyFile).parent.path, endsWith('fushi_webview_body'));

      // 通道上真正发出去的 map：没有字节，只有路径与删除标记，其余字段原样。
      final Map<String, dynamic> wire = r.toMap();
      expect(wire['data'], isNull);
      expect(wire['fushiBodyFile'], file.bodyFile);
      expect(wire['fushiBodyFileDelete'], isTrue);
      expect(wire['contentType'], 'text/html');
      expect(wire['contentEncoding'], 'utf-8');
      expect(wire['statusCode'], 200);
      expect(wire['reasonPhrase'], 'OK');
      expect(wire['headers'], <String, String>{'Cache-Control': 'no-cache'});

      // 要转成别的传输时能把字节读回来。
      expect(await webViewResponseBody(r), data);
    });

    test('阈值以下照旧走 data', () async {
      debugWebViewBodySpillOverride = true;
      final Uint8List data = _bytes(kWebViewBodySpillThreshold - 1);
      final WebResourceResponse r = await webViewResponse(data: data);
      expect(r, isNot(isA<WebViewFileBodyResponse>()));
      expect(r.data, same(data));
      expect(r.toMap().containsKey('fushiBodyFile'), isFalse);
    });

    test('原样文件直接交路径，不读、不让原生侧删', () async {
      debugWebViewBodySpillOverride = true;
      final File f = File('${temp.path}${Platform.pathSeparator}page.png')
        ..writeAsBytesSync(_bytes(10));
      final WebResourceResponse r = await webViewFileResponse(
        f,
        contentType: 'image/png',
        statusCode: 200,
        reasonPhrase: 'OK',
      );
      expect(r, isA<WebViewFileBodyResponse>());
      final Map<String, dynamic> wire = r.toMap();
      expect(wire['data'], isNull);
      expect(wire['fushiBodyFile'], f.absolute.path);
      expect(wire['fushiBodyFileDelete'], isFalse);
    });

    test('第一次使用只清过期残留，不删别的进程的在途文件', () async {
      debugWebViewBodySpillOverride = true;
      final Directory dir = Directory(
        '${temp.path}${Platform.pathSeparator}fushi_webview_body',
      )..createSync();
      // 上个进程留下的：比 TTL 旧。
      final File stale = File('${dir.path}${Platform.pathSeparator}old.body')
        ..writeAsBytesSync(_bytes(4))
        ..setLastModifiedSync(
          DateTime.now().subtract(
            kWebViewBodySpillTtl + const Duration(minutes: 1),
          ),
        );
      // Android 上 `:popup` / `:second_screen` 是独立进程、共用这个目录：它刚写好、
      // 原生侧还没打开的文件不能被本进程第一次使用时的清扫删掉。
      final File inFlight = File(
        '${dir.path}${Platform.pathSeparator}peer.body',
      )..writeAsBytesSync(_bytes(4));
      await webViewResponse(data: _bytes(kWebViewBodySpillThreshold));
      expect(stale.existsSync(), isFalse);
      expect(inFlight.existsSync(), isTrue);
      expect(dir.listSync(), hasLength(2));
    });

    test('目录被「清除缓存」删掉后重建，且不再清在途文件', () async {
      debugWebViewBodySpillOverride = true;
      final WebViewFileBodyResponse first =
          await webViewResponse(data: _bytes(kWebViewBodySpillThreshold))
              as WebViewFileBodyResponse;
      final Directory dir = File(first.bodyFile).parent;
      dir.deleteSync(recursive: true);

      final WebResourceResponse second = await webViewResponse(
        data: _bytes(kWebViewBodySpillThreshold),
      );
      expect(second, isA<WebViewFileBodyResponse>());
      final String secondPath = (second as WebViewFileBodyResponse).bodyFile;
      expect(File(secondPath).existsSync(), isTrue);

      // 再来一次：重建目录不能把上一份（可能还没被原生侧打开）删掉。
      await webViewResponse(data: _bytes(kWebViewBodySpillThreshold));
      expect(File(secondPath).existsSync(), isTrue);
    });

    test('落盘失败退回字节（不丢响应）', () async {
      debugWebViewBodySpillOverride = true;
      // 目录位置被一个普通文件占住，建不了目录。
      final File blocker = File('${temp.path}${Platform.pathSeparator}blocker')
        ..writeAsStringSync('x');
      debugWebViewBodySpillDirectory = () async =>
          Directory('${blocker.path}${Platform.pathSeparator}sub');
      debugResetWebViewBodySpill();
      final Uint8List data = _bytes(kWebViewBodySpillThreshold);
      final WebResourceResponse r = await webViewResponse(data: data);
      expect(r, isNot(isA<WebViewFileBodyResponse>()));
      expect(r.data, same(data));
    });
  });

  test('lib/ 里的拦截响应都经 webview_resource_response.dart 构造', () {
    final RegExp ctor = RegExp(r'\bWebResourceResponse\s*\(');
    final List<String> offenders = <String>[];
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.path == _helperPath) continue;
      final String code = f.maskedCode;
      for (final Match m in ctor.allMatches(code)) {
        offenders.add(
          '${f.path}:${code.substring(0, m.start).split('\n').length}',
        );
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '直接 WebResourceResponse(...) 会把字节塞进 Android 平台通道回包（BUG-5671）；'
          '改用 webViewResponse / webViewFileResponse / webViewEmptyResponse',
    );
  });

  test('vendored Android 插件按 fushiBodyFile 从文件流式供给响应体', () {
    final String ext = File(
      '$_androidJava/types/WebResourceResponseExt.java',
    ).readAsStringSync();
    expect(ext, contains('map.get("fushiBodyFile")'));
    expect(ext, contains('map.get("fushiBodyFileDelete")'));

    final String body = File(
      '$_androidJava/types/FushiResponseBody.java',
    ).readAsStringSync();
    expect(body, contains('new FileInputStream('));
    // 一次性目录名两端一致：原生侧只删这个目录里的文件。
    final RegExp dirName = RegExp(r'SPILL_DIR_NAME = "([^"]+)"');
    expect(
      dirName.firstMatch(body)?.group(1),
      AppStorageArea.webViewResponseBodyTemp.relativePath,
    );

    for (final String client in <String>[
      'InAppWebViewClient.java',
      'InAppWebViewClientCompat.java',
    ]) {
      final String src = File(
        '$_androidJava/webview/in_app_webview/$client',
      ).readAsStringSync();
      final String handler = methodBody(
        src,
        'public WebResourceResponse shouldInterceptRequest(WebView view, '
        'WebResourceRequestExt request)',
      );
      expect(
        handler,
        contains('FushiResponseBody.toWebResourceResponse('),
        reason: client,
      );
      expect(
        handler,
        isNot(contains('new ByteArrayInputStream(data)')),
        reason: '$client 的拦截应答必须经 FushiResponseBody',
      );
    }
  });
}

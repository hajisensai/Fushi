// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// BUG-6879：条漫触屏滚动交给浏览器合成线程，捏合仍归页内 JS。
///
/// 谁在滚、捏合抢不抢得过原生滚动，都由浏览器的输入管线决定，页内合成的 PointerEvent
/// 走不到那里。所以这里经 DevTools 协议的 `Input.dispatchTouchEvent` 注入**真触摸**，
/// 跑生成文档里的整份生产脚本。
void main() {
  final String? chrome =
      <String?>[
            Platform.environment['CHROME_EXECUTABLE'],
            r'C:\Program Files\Google\Chrome\Application\chrome.exe',
            r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
            '/usr/bin/google-chrome',
            '/usr/bin/chromium',
            '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
          ]
          .whereType<String>()
          .where((String path) => File(path).existsSync())
          .firstOrNull;

  // 桥桩记下全部上报；scrollBy 包一层只为数「JS 自己滚了几次」。
  const String probe = '''
<script>
window.__calls=[];
window.flutter_inappwebview={callHandler:function(){
  window.__calls.push([].slice.call(arguments));return undefined;}};
window.__jsScrolls=0;window.__cancels=0;
(function(){var f=window.scrollBy;window.scrollBy=function(){
  window.__jsScrolls++;return f.apply(window,arguments);};})();
window.addEventListener('pointercancel',function(){window.__cancels++;},true);
window.__zoom=function(){var m=/scale\\(([^)]+)\\)/.exec(
  document.getElementById('manga-canvas').style.transform||'');return m?Number(m[1]):1;};
window.__panX=function(){var m=/translate\\(([-0-9.e]+)px/.exec(
  document.getElementById('manga-canvas').style.transform||'');return m?Number(m[1]):0;};
window.__count=function(n){return window.__calls.filter(function(c){return c[0]===n;}).length;};
window.__layoutAt=function(y){return (window.scrollY+y)/window.__zoom();};
</script>''';

  String document() => mangaWindowDocument(
    <MokuroImage>[
      for (int i = 0; i < 20; i++)
        MokuroImage(
          url: 'p$i.png',
          size: const MokuroSize(800, 1280),
          blocks: const <MokuroBlock>[],
        ),
    ],
    <String>[for (int i = 0; i < 20; i++) 'p$i.png'],
    mode: MangaReadingMode.webtoon,
    spreadDirection: 'ltr',
    inlineSelectionJs: '',
    pageSpreadIndices: <int>[for (int i = 0; i < 20; i++) i],
  ).replaceFirst('<head>', '<head>$probe');

  late _Browser browser;

  setUpAll(() async {
    if (chrome != null) browser = await _Browser.launch(chrome);
  });
  tearDownAll(() async {
    if (chrome != null) await browser.close();
  });

  Future<void> open() => browser.open(document());

  void check(String name, Future<void> Function() body) => test(
    name,
    () async {
      await open();
      await body();
    },
    skip: chrome == null ? 'Chromium required; set CHROME_EXECUTABLE' : false,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  check('未放大单指滚动：浏览器接管（指针取消），JS 一次都不滚，栏只报一次', () async {
    final num y0 = await browser.number('scrollY');
    await browser.swipe(fromY: 600, toY: 200, holdMs: 200);
    expect(await browser.number('scrollY-($y0)'), closeTo(400, 25));
    expect(await browser.number('__jsScrolls'), 0);
    expect(await browser.number('__cancels'), 1);
    expect(await browser.number("__count('onMangaReaderHide')"), 1);
    expect(await browser.number("__count('onTapEmpty')"), 0);
  });

  check('斜着起手也能滚', () async {
    await browser.swipe(
      fromX: 120,
      toX: 260,
      fromY: 600,
      toY: 300,
      holdMs: 200,
    );
    expect(await browser.number('scrollY'), greaterThan(150));
  });

  check('两指捏合：只缩放不滚动，两指中点下的内容不动', () async {
    await browser.swipe(fromY: 600, toY: 200, holdMs: 200);
    final num anchor = await browser.number('__layoutAt(400)');
    await browser.pinch(centerY: 400, from: 40, to: 110, drift: 0);
    expect(await browser.number('__zoom()'), greaterThan(1.5));
    expect(await browser.number('__layoutAt(400)'), closeTo(anchor, 6));
  });

  check('两指同向移动不被当成原生双指滚动', () async {
    await browser.swipe(fromY: 600, toY: 200, holdMs: 200);
    final num y = await browser.number('scrollY');
    await browser.pinch(centerY: 500, from: 60, to: 60, drift: -200);
    expect(await browser.number('scrollY'), closeTo(y, 3));
  });

  check('滚动途中落下第二指：转为捏合，松手后恢复单指滚动', () async {
    await browser.touch('touchStart', <_Finger>[const _Finger(0, 150, 600)]);
    for (int i = 1; i <= 15; i++) {
      await browser.touch('touchMove', <_Finger>[
        _Finger(0, 150, 600 - i * 10),
      ]);
    }
    expect(await browser.number('__cancels'), 1, reason: '前提：原生已接管');
    for (int i = 0; i <= 12; i++) {
      await browser.touch(i == 0 ? 'touchStart' : 'touchMove', <_Finger>[
        _Finger(0, 150 - i * 6, 450),
        _Finger(1, 230 + i * 6, 450),
      ]);
    }
    await browser.touch('touchEnd', const <_Finger>[]);
    expect(await browser.number('__zoom()'), greaterThan(1.5));
    await browser.number('(__mangaSetZoom(100),__jsScrolls=0,0)');
    final num y = await browser.number('scrollY');
    await browser.swipe(fromY: 600, toY: 300, holdMs: 200);
    expect(await browser.number('scrollY-($y)'), closeTo(300, 25));
    expect(await browser.number('__jsScrolls'), 0);
  });

  check('放大后单指归 JS：两轴都能平移，慢拖一像素不丢', () async {
    await browser.number('(__mangaSetZoom(200),0)');
    final num x = await browser.number('__panX()');
    final num y = await browser.number('scrollY');
    await browser.swipe(
      fromX: 200,
      toX: 240,
      fromY: 600,
      toY: 540,
      steps: 150,
      holdMs: 200,
    );
    expect(await browser.number('__cancels'), 0);
    expect(await browser.number('__panX()-($x)'), closeTo(40, 1));
    expect(await browser.number('scrollY-($y)'), closeTo(60, 1.5));
  });

  check('点一下刹住滑行：不翻屏、不弹栏；停稳后再点照常', () async {
    await browser.swipe(fromY: 700, toY: 200, steps: 8, holdMs: 0);
    expect(await browser.moving(), isTrue, reason: '前提：正在惯性滑行');
    await browser.tap(200, 400);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(await browser.number("__count('onTapEmpty')"), 0);
    expect(await browser.number('__jsScrolls'), 0);
    expect(await browser.moving(), isFalse);
    await browser.tap(200, 400);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(await browser.number("__count('onTapEmpty')"), 1);
  });

  check('只有视口高度变（固定栏显隐）：滚动位置不动；宽度变才重投影', () async {
    await browser.number('(scrollTo(0,3000),0)');
    await browser.number('(scrollTo(0,3037),0)');
    await browser.resize(412, 700);
    expect(await browser.number('scrollY'), 3037);
    // 宽度变后的重投影用滚动上报记下的位置（120 ms 节流），等它记完。
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await browser.resize(600, 700);
    // 页高 659 → 960：第 4 页内 0.61 处仍在视口顶。
    expect(await browser.number('scrollY'), closeTo(4423, 15));
  });
}

class _Finger {
  const _Finger(this.id, this.x, this.y);
  final int id;
  final double x;
  final double y;

  Map<String, Object> toJson() => <String, Object>{'id': id, 'x': x, 'y': y};
}

/// 一个 headless Chrome + 一条 DevTools 连接（只用到的那几个命令）。
class _Browser {
  _Browser._(this._process, this._socket, this._temp);

  final Process _process;
  final WebSocket _socket;
  final Directory _temp;
  final Map<int, Completer<Map<String, dynamic>>> _pending =
      <int, Completer<Map<String, dynamic>>>{};
  int _id = 0;
  int _doc = 0;

  static Future<_Browser> launch(String executable) async {
    final Directory temp = Directory.systemTemp.createTempSync(
      'manga-native-scroll-',
    );
    final Process process = await Process.start(executable, <String>[
      '--headless',
      '--disable-features=MacAppCodeSignClone',
      '--do-not-de-elevate',
      '--no-sandbox',
      '--disable-gpu',
      '--no-first-run',
      '--disable-background-networking',
      '--remote-debugging-port=0',
      '--touch-events=enabled',
      '--user-data-dir=${temp.path}/profile',
      'about:blank',
    ]);
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    final File portFile = File('${temp.path}/profile/DevToolsActivePort');
    final Stopwatch clock = Stopwatch()..start();
    while (!portFile.existsSync() || portFile.readAsLinesSync().isEmpty) {
      if (clock.elapsed > const Duration(seconds: 30)) {
        process.kill(ProcessSignal.sigkill);
        fail('headless Chrome 30 s 内没有开出 DevTools 端口');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final int port = int.parse(portFile.readAsLinesSync().first.trim());
    final HttpClient client = HttpClient();
    String? url;
    while (url == null) {
      final HttpClientResponse response = await (await client.get(
        '127.0.0.1',
        port,
        '/json',
      )).close();
      final List<dynamic> tabs =
          jsonDecode(await response.transform(utf8.decoder).join())
              as List<dynamic>;
      for (final Map<String, dynamic> tab in tabs.cast()) {
        if (tab['type'] == 'page') url = tab['webSocketDebuggerUrl'] as String;
      }
    }
    client.close();
    final _Browser browser = _Browser._(
      process,
      await WebSocket.connect(url),
      temp,
    );
    browser._socket.listen((dynamic raw) {
      final Map<String, dynamic> message =
          jsonDecode(raw as String) as Map<String, dynamic>;
      browser._pending.remove(message['id'])?.complete(message);
    });
    await browser._send('Emulation.setTouchEmulationEnabled', <String, Object>{
      'enabled': true,
      'maxTouchPoints': 5,
    });
    return browser;
  }

  Future<Map<String, dynamic>> _send(
    String method, [
    Map<String, Object> params = const <String, Object>{},
  ]) async {
    final int id = ++_id;
    final Completer<Map<String, dynamic>> done =
        Completer<Map<String, dynamic>>();
    _pending[id] = done;
    _socket.add(
      jsonEncode(<String, Object>{
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    final Map<String, dynamic> reply = await done.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => fail('$method 没有答复'),
    );
    if (reply['error'] != null) fail('$method: ${reply['error']}');
    return reply['result'] as Map<String, dynamic>;
  }

  Future<void> open(String html) async {
    final File file = File('${_temp.path}/doc${_doc++}.html')
      ..writeAsStringSync(html);
    await resize(412, 860, settle: false);
    await _send('Page.navigate', <String, Object>{'url': file.uri.toString()});
    final Stopwatch clock = Stopwatch()..start();
    while (await number(
          "(location.href.endsWith('/doc${_doc - 1}.html')&&"
          "document.readyState==='complete'&&typeof __zoom==='function')?1:0",
        ) !=
        1) {
      if (clock.elapsed > const Duration(seconds: 20)) fail('文档没装完');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    // load 后的双 rAF 重投影落定，再清掉装载期的计数。
    await frames(4);
    await number('(__calls.length=0,__jsScrolls=0,__cancels=0,0)');
  }

  Future<num> number(String expression) async {
    final Map<String, dynamic> reply = await _send(
      'Runtime.evaluate',
      <String, Object>{
        'expression': expression,
        'returnByValue': true,
        'awaitPromise': true,
      },
    );
    if (reply['exceptionDetails'] != null) {
      fail('$expression: ${reply['exceptionDetails']}');
    }
    return (reply['result'] as Map<String, dynamic>)['value'] as num;
  }

  Future<void> frames(int count) => number(
    'new Promise(function(done){var n=$count;(function f(){'
    'if(n--<=0)done(0);else requestAnimationFrame(f);})();})',
  );

  Future<bool> moving() async {
    final num y = await number('scrollY');
    await frames(4);
    return await number('scrollY') != y;
  }

  Future<void> resize(int width, int height, {bool settle = true}) async {
    await _send('Emulation.setDeviceMetricsOverride', <String, Object>{
      'width': width,
      'height': height,
      'deviceScaleFactor': 1,
      'mobile': true,
    });
    if (settle) await frames(4);
  }

  Future<void> touch(String type, List<_Finger> fingers) =>
      _send('Input.dispatchTouchEvent', <String, Object>{
        'type': type,
        'touchPoints': <Object>[for (final _Finger f in fingers) f.toJson()],
      });

  /// 单指从 [fromY] 拖到 [toY]；[holdMs] > 0 时按住停稳再抬（不带惯性）。
  Future<void> swipe({
    required double fromY,
    required double toY,
    required int holdMs,
    double fromX = 200,
    double toX = 200,
    int steps = 25,
  }) async {
    await touch('touchStart', <_Finger>[_Finger(0, fromX, fromY)]);
    for (int i = 1; i <= steps; i++) {
      await touch('touchMove', <_Finger>[
        _Finger(
          0,
          fromX + (toX - fromX) * i / steps,
          fromY + (toY - fromY) * i / steps,
        ),
      ]);
    }
    if (holdMs > 0) await Future<void>.delayed(Duration(milliseconds: holdMs));
    await touch('touchEnd', const <_Finger>[]);
    await frames(2);
  }

  /// 两指以 (206, [centerY]) 为中点，半指距 [from] → [to]，中点纵向挪 [drift]。
  Future<void> pinch({
    required double centerY,
    required double from,
    required double to,
    required double drift,
  }) async {
    await touch('touchStart', <_Finger>[_Finger(0, 206 - from, centerY)]);
    for (int i = 0; i <= 15; i++) {
      final double d = from + (to - from) * i / 15;
      final double y = centerY + drift * i / 15;
      await touch(i == 0 ? 'touchStart' : 'touchMove', <_Finger>[
        _Finger(0, 206 - d, y),
        _Finger(1, 206 + d, y),
      ]);
    }
    await touch('touchEnd', const <_Finger>[]);
    await frames(2);
  }

  Future<void> tap(double x, double y) async {
    await touch('touchStart', <_Finger>[_Finger(0, x, y)]);
    await touch('touchEnd', const <_Finger>[]);
  }

  Future<void> close() async {
    try {
      await _send('Browser.close');
    } on Object {
      _process.kill(ProcessSignal.sigkill);
    }
    await _process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        _process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    await _socket.close();
    // Windows 上 profile 句柄可能晚一拍才放开。
    for (int i = 0; i < 20; i++) {
      try {
        _temp.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}

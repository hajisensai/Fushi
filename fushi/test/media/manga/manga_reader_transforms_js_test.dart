import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

void main() {
  final String document = mangaWindowDocument(
    const <MokuroImage>[
      MokuroImage(
        url: 'page.png',
        size: MokuroSize(1000, 600),
        blocks: <MokuroBlock>[],
      ),
    ],
    const <String>['page.png'],
    mode: MangaReadingMode.spread,
    spreadDirection: 'rtl',
    inlineSelectionJs: '',
    readerPreferences: const MangaReaderPreferences(
      cropBorders: true,
      rotateWidePages: true,
      automaticBackground: true,
    ),
  );

  Future<void> runJs(String code) async {
    final Directory directory = Directory.systemTemp.createTempSync(
      'manga-transforms-',
    );
    try {
      final File script = File('${directory.path}/verify.js')
        ..writeAsStringSync(code);
      final ProcessResult result = await Process.run('node', <String>[
        script.path,
      ], runInShell: Platform.isWindows);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    } finally {
      directory.deleteSync(recursive: true);
    }
  }

  String section(String start, String end) => document.substring(
    document.indexOf(start),
    document.indexOf(end, document.indexOf(start)),
  );

  /// `_layoutSource` 末尾调 `_refitPage`（按显示尺寸取图，BUG-4658）：抽生成文档里
  /// 真实的取图段（`FIT_IMAGES` … `_scheduleRefit`）一起跑。
  String fitSection(String doc) => doc.substring(
    doc.indexOf('  var FIT_IMAGES = '),
    doc.indexOf('  function _layoutSource(page){'),
  );

  test('generated gesture script parses as executable JavaScript', () async {
    final String script = section('(function(){', '</script>');
    await runJs('new Function(${_jsString(script)});');
  });

  test(
    'crop and rotation share bitmap and OCR coordinates and invert for capture',
    () async {
      final String layout = section(
        '  function _layoutSource(page){',
        '  function _inspectSource(page){',
      );
      final String inverse = section(
        '  window.__mangaViewportToPageRect = function',
        '  _applyCanvas();\n  // ── spread',
      );
      await runJs('''
const assert=require('node:assert/strict');
const source={style:{}};
const page={dataset:{pw:'1000',ph:'600',spreadPages:'1'},style:{},
  __crop:{x:100,y:50,width:800,height:500},
  querySelector:(selector)=>selector==='.manga-source'?source:null,
  getBoundingClientRect:()=>({left:20,top:30,width:500,height:800})};
const window={innerWidth:1000,innerHeight:800};
const document={querySelector:()=>page};
const USER_TURNS=0,ROTATE_WIDE=true,IS_WEBTOON=false,RESERVE_R=0,RESERVE_B=0;
${fitSection(document)}
$layout
$inverse
_layoutSource(page);
assert.equal(page.style.width,'500px');
assert.equal(page.style.height,'800px');
assert.equal(source.style.width,'1000px');
assert.equal(source.style.height,'600px');
assert.equal(source.style.transform,'matrix(0,1,-1,0,550,-100)');
assert.deepEqual(window.__mangaViewportToPageRect(0,20,30,500,800),
  {x:100,y:50,width:800,height:500});
assert.deepEqual(window.__mangaViewportToPageRect(0,145,230,125,200),
  {x:300,y:300,width:200,height:125});
page.__turns=0;
assert.deepEqual(window.__mangaViewportToPageRect(0,20,30,500,800),
  {x:100,y:50,width:800,height:500});
''');
    },
  );

  test(
    'pixel crop ignores uniform margins and preserves blank pages',
    () async {
      final String inspect = section(
        '  function _layoutSource(page){',
        '  var _pagesLaidOut = false;',
      );
      await runJs('''
const assert=require('node:assert/strict');
let pixels=new Uint8ClampedArray(10*10*4).fill(255);
for(let y=2;y<8;y++)for(let x=2;x<8;x++){
  const i=(y*10+x)*4;pixels[i]=pixels[i+1]=pixels[i+2]=0;
}
const image={complete:true,naturalWidth:10,naturalHeight:10,attrs:{},
  getAttribute(k){return k in this.attrs?this.attrs[k]:null;},
  setAttribute(k,v){this.attrs[k]=String(v);},removeAttribute(k){delete this.attrs[k];}};
let ZOOM=1;
const source={style:{}};
const page={dataset:{pw:'1000',ph:'600',spreadPages:'1'},style:{},
  querySelector:(selector)=>selector==='img'?image:source};
const window={innerWidth:1000,innerHeight:800};
const document={body:{style:{}},documentElement:{style:{}},querySelector:()=>page,
  createElement:()=>({getContext:()=>({drawImage:()=>{},getImageData:()=>({data:pixels})})})};
const USER_TURNS=0,ROTATE_WIDE=true,IS_WEBTOON=false,CURRENT=0,RESERVE_R=0,RESERVE_B=0;
function _refitPage(){}
function _bridge(){return null;}
${fitSection(document)}
$inspect
_inspectSource(page);
assert.deepEqual(page.__crop,{x:100,y:60,width:800,height:480});
assert.equal(document.body.style.background,'#fff');
assert.equal(source.style.transform,'matrix(0,1,-1,0,540,-100)');
delete page.__crop;pixels.fill(255);
_inspectSource(page);
assert.equal(page.__crop,undefined);
assert.equal(source.style.width,'1000px');
''');
    },
  );

  test(
    'long strip pages snap to device pixels and overlap one device pixel',
    () async {
      final String webtoon = mangaWindowDocument(
        const <MokuroImage>[
          MokuroImage(
            url: 'a.png',
            size: MokuroSize(720, 3001),
            blocks: <MokuroBlock>[],
          ),
        ],
        const <String>['a.png'],
        mode: MangaReadingMode.webtoon,
        spreadDirection: 'ltr',
        inlineSelectionJs: '',
        readerPreferences: const MangaReaderPreferences(),
      );
      final int start = webtoon.indexOf('  function _layoutSource(page){');
      final String layout = webtoon.substring(
        start,
        webtoon.indexOf('  function _inspectSource(page){', start),
      );
      await runJs('''
const assert=require('node:assert/strict');
function mk(prev, gap){
  const source={style:{}};
  return {dataset:{pw:'720',ph:'3001',spreadPages:'1'},style:{},
    previousElementSibling:prev,__gap:gap,
    querySelector:(selector)=>selector==='.manga-source'?source:null,source};
}
const window={innerWidth:393,innerHeight:852,devicePixelRatio:2.75};
function getComputedStyle(el){return {marginBottom:el.__gap?'12px':'0px'};}
const USER_TURNS=0,ROTATE_WIDE=false,IS_WEBTOON=true,IS_VERTICAL_PAGED=false,RESERVE_R=0,RESERVE_B=0;
${fitSection(webtoon)}
$layout
const first=mk(null,false), second=mk(first,false), afterGap=mk(mk(null,true),false);
[first,second,afterGap].forEach(_layoutSource);
// 393/720*3001 = 1638.07… CSS px → 4504.7 device px; must land on a whole one.
const devicePx=parseFloat(first.style.height)*2.75;
assert.ok(Math.abs(devicePx-Math.round(devicePx))<1e-6, first.style.height);
assert.equal(first.style.marginTop,'');
assert.equal(second.style.marginTop,(-1/2.75)+'px');
// 有间距（webtoonGaps）时页缝是有意的，不能被压掉。
assert.equal(afterGap.style.marginTop,'');
// 图像的纵向缩放必须跟着对齐后的页高走，否则图和页框之间又留一条缝。
const sy=Number(first.source.style.transform.split(',')[3]);
assert.ok(Math.abs(sy*3001-parseFloat(first.style.height))<1e-6);
''');
    },
  );

  test(
    'two-page spread pages snap to device pixels and overlap one device pixel',
    () async {
      String layoutOf({required double gutter}) {
        final String doc = mangaWindowDocument(
          const <MokuroImage>[
            MokuroImage(
              url: 'a.png',
              size: MokuroSize(1003, 1427),
              blocks: <MokuroBlock>[],
            ),
            MokuroImage(
              url: 'b.png',
              size: MokuroSize(1003, 1427),
              blocks: <MokuroBlock>[],
            ),
          ],
          const <String>['a.png', 'b.png'],
          mode: MangaReadingMode.spread,
          spreadDirection: 'rtl',
          pagesPerSpread: const <int>[2, 2],
          inlineSelectionJs: '',
          readerPreferences: const MangaReaderPreferences(),
          spreadGutterPx: gutter,
        );
        final int start = doc.indexOf('  function _layoutSource(page){');
        return doc.substring(
          start,
          doc.indexOf('  function _inspectSource(page){', start),
        );
      }

      String gutterFlag(double gutter) {
        final String doc = mangaWindowDocument(
          const <MokuroImage>[
            MokuroImage(
              url: 'a.png',
              size: MokuroSize(1003, 1427),
              blocks: <MokuroBlock>[],
            ),
          ],
          const <String>['a.png'],
          mode: MangaReadingMode.spread,
          spreadDirection: 'rtl',
          inlineSelectionJs: '',
          readerPreferences: const MangaReaderPreferences(),
          spreadGutterPx: gutter,
        );
        final RegExpMatch? m = RegExp(
          r'var SPREAD_GUTTER = (true|false);',
        ).firstMatch(doc);
        return m == null ? 'undefined' : m.group(1)!;
      }

      String scenario(String layout, String gutter) =>
          '''
(function(){
const assert=require('node:assert/strict');
function mk(prev, slots){
  const source={style:{}};
  return {dataset:{pw:'1003',ph:'1427',spreadPages:slots},style:{},
    previousElementSibling:prev,
    querySelector:(selector)=>selector==='.manga-source'?source:null,source};
}
// 反馈截图的窗口：2221 CSS px 宽，125% 缩放。
const window={innerWidth:2221,innerHeight:1157,devicePixelRatio:1.25};
function _refitPage(){}
function _updateCrisp(){}
function _viewportReady(){ return true; }
const USER_TURNS=0,ROTATE_WIDE=false,IS_WEBTOON=false,IS_VERTICAL_PAGED=false,RESERVE_R=0,RESERVE_B=0;
const SPREAD_GUTTER=$gutter;
$layout
const inner=mk(null,'2'), outer=mk(inner,'2'), single=mk(null,'1');
[inner,outer,single].forEach(_layoutSource);
return {inner,outer,single};
})()''';

      await runJs('''
const assert=require('node:assert/strict');
const r=${scenario(layoutOf(gutter: 0), gutterFlag(0))};
for (const p of [r.inner,r.outer]) {
  // 1157/1427*1003 = 813.2… CSS px → 1016.5 device px；必须落在整物理像素上。
  const devicePx=parseFloat(p.style.width)*1.25;
  assert.ok(Math.abs(devicePx-Math.round(devicePx))<1e-6, p.style.width);
  // 图像的横向缩放跟着对齐后的页宽走，图和页框之间不能再留缝。
  const sx=Number(p.source.style.transform.split('(')[1].split(',')[0]);
  assert.ok(Math.abs(sx*1003-parseFloat(p.style.width))<1e-6, p.source.style.transform);
}
// 跨页里靠后的那页向对面页压一个物理像素；margin-inline-start 跟着跨页的
// direction 走，RTL / LTR 都朝向对面页。
assert.equal(r.inner.style.marginInlineStart,'');
assert.equal(r.outer.style.marginInlineStart,(-1/1.25)+'px');
// 单页跨页没有对面页。
assert.ok(!r.single.style.marginInlineStart);
// 折叠屏铰链缝是有意留的，不能被压掉。
const g=${scenario(layoutOf(gutter: 24), gutterFlag(24))};
assert.equal(g.outer.style.marginInlineStart,'');
''');
    },
  );

  test('long strip gaps follow the reading mode, not showPageGaps', () {
    String rule(MangaReadingMode mode, {required bool showPageGaps}) {
      final String doc = mangaWindowDocument(
        const <MokuroImage>[
          MokuroImage(
            url: 'a.png',
            size: MokuroSize(720, 2000),
            blocks: <MokuroBlock>[],
          ),
        ],
        const <String>['a.png'],
        mode: mode,
        spreadDirection: 'ltr',
        inlineSelectionJs: '',
        readerPreferences: MangaReaderPreferences(
          mode: mode,
          showPageGaps: showPageGaps,
        ),
      );
      final int start = doc.indexOf('.manga-page{width:');
      return doc.substring(start, doc.indexOf('}', start));
    }

    // 「条漫」：showPageGaps 默认开也不能留缝（BUG-3749 的满屏黑线）。
    expect(
      rule(MangaReadingMode.webtoon, showPageGaps: true),
      isNot(contains('margin-bottom')),
    );
    expect(
      rule(MangaReadingMode.webtoonGaps, showPageGaps: false),
      contains('margin-bottom:12px'),
    );
  });

  test(
    'fling velocity averages the recent window, not the last event',
    () async {
      final String webtoon = mangaWindowDocument(
        const <MokuroImage>[
          MokuroImage(
            url: 'a.png',
            size: MokuroSize(720, 3000),
            blocks: <MokuroBlock>[],
          ),
        ],
        const <String>['a.png'],
        mode: MangaReadingMode.webtoon,
        spreadDirection: 'ltr',
        inlineSelectionJs: '',
      );
      final int start = webtoon.indexOf(
        '  function _releaseVelocity(drag, upT){',
      );
      final String velocity = webtoon.substring(
        start,
        webtoon.indexOf('  function _startFlick(vy){', start),
      );
      await runJs('''
const assert=require('node:assert/strict');
$velocity
// 最后一次事件间隔 1ms、只挪 0.2px：旧实现得到 200px/s，几乎不滑。
const drag={vy:200,samples:[{t:0,y:0},{t:50,y:-100},{t:99,y:-199.8},{t:100,y:-200}]};
assert.equal(_releaseVelocity(drag,104),-2000);
// 手指停住 80ms 后才抬：不带惯性。
assert.equal(_releaseVelocity(drag,180),0);
''');
    },
  );

  test(
    'split wide page consumes exactly two halves in reading direction',
    () async {
      for (final String direction in <String>['rtl', 'ltr']) {
        final String splitDocument = mangaWindowDocument(
          const <MokuroImage>[
            MokuroImage(
              url: 'wide.png',
              size: MokuroSize(1000, 500),
              blocks: <MokuroBlock>[],
            ),
          ],
          const <String>['wide.png'],
          mode: MangaReadingMode.spread,
          spreadDirection: direction,
          inlineSelectionJs: '',
          splitWidePages: true,
        );
        final int halfStart = splitDocument.indexOf(
          '  function _applyPageHalf(){',
        );
        final String half = splitDocument.substring(
          halfStart,
          splitDocument.indexOf('  function _applyStartPan(){', halfStart),
        );
        final int turnStart = splitDocument.indexOf(
          '  window.__mangaTurnWithinPage = function',
        );
        final String turn = splitDocument.substring(
          turnStart,
          splitDocument.indexOf('  // Bridge helper', turnStart),
        );
        // 「这页分不分」的唯一判据：显示朝向（_pageDisplayBox）→ _currentPageSplits。
        final int displayStart = splitDocument.indexOf(
          '  var WIDE_PAGE_RATIO = ',
        );
        final String display = splitDocument.substring(
          displayStart,
          splitDocument.indexOf('  // 只排版、不换图', displayStart),
        );
        final int wideStart = splitDocument.indexOf(
          '  function _currentPageIsWide(){',
        );
        final String wide = splitDocument.substring(
          wideStart,
          splitDocument.indexOf('  // 宽页自动放大的记账', wideStart),
        );
        await runJs('''
const assert=require('node:assert/strict');
const page={style:{},offsetWidth:1000,offsetHeight:500,offsetLeft:0,offsetTop:0,
  closest:()=>({offsetLeft:0}),dataset:{pw:'1000',ph:'500'}};
const document={querySelector:()=>page};
const window={innerWidth:1000,innerHeight:1000};
const SPLIT_WIDE=true,USER_TURNS=0,ROTATE_WIDE=false,IS_WEBTOON=false,CURRENT=0;
let PAGE_HALF=0,ZOOM=1,PAN_X=0,PAN_Y=0,SPLIT_ACTIVE=false;
function _clampZoom(value){return value;}
function _applyCanvas(){}
$display
$wide
$half
$turn
_applyPageHalf();
assert.equal(ZOOM,2);assert.equal(PAN_X,${direction == 'rtl' ? -1000 : 0});
assert.equal(window.__mangaTurnWithinPage(true),true);
assert.equal(PAN_X,${direction == 'rtl' ? 0 : -1000});
assert.equal(window.__mangaTurnWithinPage(true),false);
assert.equal(window.__mangaTurnWithinPage(false),true);
assert.equal(PAN_X,${direction == 'rtl' ? -1000 : 0});
// Landscape fit is height-limited: the other half would otherwise be visible
// in the 350px gutter. Clip only painting/hit-testing, preserving source size.
page.offsetWidth=1600;page.offsetHeight=800;
window.innerWidth=1600;window.innerHeight=900;
_applyPageHalf();
assert.equal(ZOOM,1.125);
assert.equal(PAN_X,${direction == 'rtl' ? -550 : 350});
assert.equal(page.style.clipPath,'${direction == 'rtl' ? 'inset(0 0 0 50%)' : 'inset(0 50% 0 0)'}');
assert.equal(page.offsetWidth,1600);assert.equal(page.offsetHeight,800);
assert.equal(window.__mangaTurnWithinPage(true),true);
assert.equal(PAN_X,${direction == 'rtl' ? 350 : -550});
assert.equal(page.style.clipPath,'${direction == 'rtl' ? 'inset(0 50% 0 0)' : 'inset(0 0 0 50%)'}');
''');
      }
    },
  );

  test('取页失败的页可以重取：换带 retry 参数的新 URL，只认失败页', () async {
    expect(
      document,
      contains("image.addEventListener('error'"),
      reason: '失败要打标记，否则整章不重开这页就一直白着',
    );
    final String retry = section('  var RETRY_SERIAL = 0;', '  // 摆位是「重投影」');
    await runJs('''
function el(attrs){
  return {
    attrs: attrs,
    getAttribute: function(k){ return k in this.attrs ? this.attrs[k] : null; },
    setAttribute: function(k, v){ this.attrs[k] = String(v); },
    removeAttribute: function(k){ delete this.attrs[k]; },
  };
}
var img = el({src: 'https://fushi.local/img/a.png?v=3', loading: 'lazy'});
Object.defineProperty(img, 'src', {
  get: function(){ return this.attrs.src; },
  set: function(v){ this.attrs.src = v; },
});
var page = el({'data-page': '0', 'data-spread': '0', 'data-load-failed': '1'});
page.querySelector = function(){ return img; };
page.getBoundingClientRect = function(){ return {left: 0, top: 0, right: 100, bottom: 100}; };
var document = {
  querySelectorAll: function(){
    return page.getAttribute('data-load-failed') === '1' ? [page] : [];
  },
};
$retry
function check(cond, msg){ if (!cond) { console.error(msg); process.exit(1); } }
check(!_retryFailedPageAt(200, 200), 'tap outside the failed page must not retry');
check(!_retryFailedPageAt(5, 50), 'tap on the failed page away from the retry icon must not retry');
check(_retryFailedPageAt(50, 50), 'tap on the retry icon retries it');
check(img.src === 'https://fushi.local/img/a.png?v=3&retry=1', 'retry url: ' + img.src);
check(img.attrs.loading === 'eager', 'retry is requested now, not lazily');
check(page.getAttribute('data-load-failed') === null, 'failure mark cleared');
check(!_retryPageImage(page), 'a page that did not fail is never re-requested');
page.setAttribute('data-load-failed', '1');
_retryFailedPagesWhere(function(p){ return Number(p.getAttribute('data-spread')) === 0; });
check(img.src === 'https://fushi.local/img/a.png?v=3&retry=2', 'second retry keeps base url: ' + img.src);
''');
  });

  test('失败页上左右翻页热区照常翻页，只有中央重试符号触发重取', () async {
    final String retry = section('  var RETRY_SERIAL = 0;', '  // 摆位是「重投影」');
    final String tap = section(
      '  var TAP_ZONE_PAGING = ',
      '  function _end(x, y){',
    );
    await runJs('''
function el(attrs){
  return {
    attrs: attrs,
    getAttribute: function(k){ return k in this.attrs ? this.attrs[k] : null; },
    setAttribute: function(k, v){ this.attrs[k] = String(v); },
    removeAttribute: function(k){ delete this.attrs[k]; },
    appendChild: function(){},
    remove: function(){},
    style: {},
  };
}
var img = el({src: 'https://fushi.local/img/a.png', loading: 'lazy'});
Object.defineProperty(img, 'src', {
  get: function(){ return this.attrs.src; },
  set: function(v){ this.attrs.src = v; },
});
// 单页模式：失败页铺满 1000x1000 视口。
var page = el({'data-page': '0', 'data-spread': '0', 'data-load-failed': '1'});
page.querySelector = function(){ return img; };
page.getBoundingClientRect = function(){ return {left: 0, top: 0, right: 1000, bottom: 1000}; };
var document = {
  querySelectorAll: function(){
    return page.getAttribute('data-load-failed') === '1' ? [page] : [];
  },
  createElement: function(){ return el({}); },
  getElementById: function(){ return null; },
  addEventListener: function(){},
  body: {appendChild: function(){}},
};
// 未放大（BUG-3634 的放大态判据住在 canvas zoom 段，本 harness 不截那段）。
function _userZoomedIn(){ return false; }
var calls = [];
var window = {
  innerWidth: 1000, innerHeight: 1000,
  flutter_inappwebview: {callHandler: function(name, arg){ calls.push([name, arg]); }},
};
var timers = [];
var setTimeout = function(fn){ timers.push(fn); return timers.length; };
var clearTimeout = function(){};
var IS_WEBTOON = false;
function _bridge(){ return window.flutter_inappwebview; }
function _selectOcrChar(){ return false; }
function _doubleTapZoom(){}
$retry
$tap
function check(cond, msg){ if (!cond) { console.error(msg); process.exit(1); } }
function failAgain(){ page.setAttribute('data-load-failed', '1'); }
// 左右热区：失败页上照常翻页，且不重取。
_onTap(20, 500);
check(calls.length === 1 && calls[0][0] === 'onMangaTurn', 'left zone must turn on a failed page: ' + JSON.stringify(calls));
check(page.getAttribute('data-load-failed') === '1', 'left zone tap must not retry');
_onTap(980, 500);
check(calls.length === 2 && calls[1][0] === 'onMangaTurn' && calls[1][1] !== calls[0][1], 'right zone must turn the other way: ' + JSON.stringify(calls));
check(page.getAttribute('data-load-failed') === '1', 'right zone tap must not retry');
// 重取后源仍挂、马上又失败：热区依旧能翻走（不会卡在失败页上）。
_onTap(500, 500);
check(page.getAttribute('data-load-failed') === null, 'tap on the centre retry icon retries');
check(calls.length === 2, 'retry tap does nothing else: ' + JSON.stringify(calls));
failAgain();
_onTap(20, 500);
check(calls.length === 3 && calls[2][0] === 'onMangaTurn', 'still turns after a failed retry');
// 命中区 ≥48dp：图标外缘 ±30px 内仍算重试。
_onTap(530, 470);
check(page.getAttribute('data-load-failed') === null, 'retry hit area is at least 48dp');
failAgain();
// 中央空白但不在图标上：不重取，走空白单击。
_onTap(500, 200);
check(page.getAttribute('data-load-failed') === '1', 'blank centre away from the icon must not retry');
''');
  });

  test(
    'filter values preserve zero adjustment and isolate bitmap color effects',
    () {
      expect(
        mangaImageFilterCss(const MangaReaderPreferences()),
        'invert(0) grayscale(0) brightness(1.0) contrast(1.0) saturate(1.0)',
      );
      expect(
        mangaImageFilterCss(
          const MangaReaderPreferences(
            invertColors: true,
            grayscale: true,
            brightness: 25,
            contrast: 150,
            saturation: 50,
          ),
        ),
        'invert(1) grayscale(1) brightness(1.25) contrast(1.5) saturate(0.5)',
      );
      // 恒等滤镜不下发：超高长条页图上的滤镜离屏面会越过纹理上限画成空白。
      expect(
        mangaImageFilterIsIdentity(const MangaReaderPreferences()),
        isTrue,
      );
      expect(
        mangaImageFilterIsIdentity(const MangaReaderPreferences(brightness: 5)),
        isFalse,
      );
      expect(document, contains('.manga-source img{filter:none;}'));
      expect(document, contains('class="manga-source"'));
      expect(document, contains('source.insertAdjacentHTML'));
    },
  );

  test(
    'user page rotation: matrix, capture inverse and webtoon fit agree for every quarter turn',
    () async {
      for (final bool webtoon in <bool>[false, true]) {
        for (final int turns in <int>[1, 2, 3]) {
          final String doc = mangaWindowDocument(
            const <MokuroImage>[
              MokuroImage(
                url: 'page.png',
                size: MokuroSize(1000, 600),
                blocks: <MokuroBlock>[],
              ),
            ],
            const <String>['page.png'],
            mode: webtoon ? MangaReadingMode.webtoon : MangaReadingMode.spread,
            spreadDirection: 'rtl',
            inlineSelectionJs: '',
            // 用户旋转存在时不再叠加宽页自动旋转。
            readerPreferences: MangaReaderPreferences(
              rotateWidePages: true,
              pageRotation: '${turns * 90}',
            ),
          );
          final int start = doc.indexOf('  function _layoutSource(page){');
          final String layout = doc.substring(
            start,
            doc.indexOf('  function _inspectSource(page){', start),
          );
          final String inverse = doc.substring(
            doc.indexOf('  window.__mangaViewportToPageRect = function'),
            doc.indexOf('  _applyCanvas();\n  // ── spread'),
          );
          await runJs('''
const assert=require('node:assert/strict');
const source={style:{}};
let box={left:20,top:30,width:0,height:0};
const page={dataset:{pw:'1000',ph:'600',spreadPages:'1'},style:{},
  querySelector:(selector)=>selector==='.manga-source'?source:null,
  getBoundingClientRect:()=>box};
const window={innerWidth:1000,innerHeight:800};
const document={querySelector:()=>page};
const USER_TURNS=$turns,ROTATE_WIDE=true,IS_WEBTOON=$webtoon,IS_VERTICAL_PAGED=false,RESERVE_R=0,RESERVE_B=0;
${fitSection(doc)}
$layout
$inverse
_layoutSource(page);
assert.equal(page.__turns,$turns);
const odd=$turns%2===1;
const w=parseFloat(page.style.width),h=parseFloat(page.style.height);
// 奇数圈交换显示框的长宽：1000×600 的源页转成竖向框。
assert.ok(odd?h>w:w>h,page.style.width+'x'+page.style.height);
box={left:20,top:30,width:w,height:h};
const m=source.style.transform.match(/matrix\\((.*)\\)/)[1].split(',').map(Number);
const map=(x,y)=>({x:m[0]*x+m[2]*y+m[4]+20,y:m[1]*x+m[3]*y+m[5]+30});
// 源页矩形（100,200,50×30）经矩阵落到视口，再经反算必须回到原矩形。
const a=map(100,200),b=map(150,230);
const rect={x:Math.min(a.x,b.x),y:Math.min(a.y,b.y),
  w:Math.abs(a.x-b.x),h:Math.abs(a.y-b.y)};
const back=window.__mangaViewportToPageRect(0,rect.x,rect.y,rect.w,rect.h);
assert.ok(Math.abs(back.x-100)<1e-6&&Math.abs(back.y-200)<1e-6&&
  Math.abs(back.width-50)<1e-6&&Math.abs(back.height-30)<1e-6,JSON.stringify(back));
// 整页四个角都落在显示框内（矩阵没有把页转出框）。
for(const [x,y] of [[0,0],[1000,0],[0,600],[1000,600]]){
  const p=map(x,y);
  assert.ok(p.x>=20-1e-6&&p.x<=20+w+1e-6&&p.y>=30-1e-6&&p.y<=30+h+1e-6,JSON.stringify(p));
}
''');
        }
      }
    },
  );

  test('宽页判据按显示朝向：转 90° 后横向源页不自动放大，竖向源页才放大（PR #5222 审查）', () async {
    final String doc = mangaWindowDocument(
      const <MokuroImage>[
        MokuroImage(
          url: 'page.png',
          size: MokuroSize(1000, 600),
          blocks: <MokuroBlock>[],
        ),
      ],
      const <String>['page.png'],
      mode: MangaReadingMode.spread,
      spreadDirection: 'rtl',
      inlineSelectionJs: '',
      readerPreferences: const MangaReaderPreferences(
        autoZoomWide: true,
        pageRotation: '90',
      ),
    );
    expect(doc, contains('var USER_TURNS = 1;'));
    expect(doc, contains('var AUTO_ZOOM_WIDE = true;'));
    String cut(String start, String end) {
      final int from = doc.indexOf(start);
      expect(from, greaterThanOrEqualTo(0), reason: start);
      final int to = doc.indexOf(end, from);
      expect(to, greaterThan(from), reason: end);
      return doc.substring(from, to);
    }

    final String layout = cut(
      '  function _layoutSource(page){',
      '  function _inspectSource(page){',
    );
    final String wide = cut(
      '  function _recenterPan(){',
      '  function _applyPageHalf(){',
    );
    // 视口 1000×400（横屏）：竖向显示的页受高度限制，两侧留空——按原图把它当宽页
    // 放大到视口宽，上下就被裁掉。
    await runJs('''
const assert=require('node:assert/strict');
let USER_TURNS=1,ROTATE_WIDE=false,AUTO_ZOOM_WIDE=true,PAN_WIDE=false,SPLIT_WIDE=true;
const IS_WEBTOON=false,IS_VERTICAL_PAGED=false,RESERVE_R=0,RESERVE_B=0,SPREAD_GUTTER=false;
const CURRENT=0,ZOOM_MAX=5,ZOOM_REST_DEFAULT=1;
let ZOOM=1,ZOOM_REST=1,PAN_X=0,PAN_Y=0,SPLIT_ACTIVE=false,halves=0,canvas=0;
const window={innerWidth:1000,innerHeight:400};
function makePage(pw,ph){
  const source={style:{}};
  return {dataset:{pw:String(pw),ph:String(ph),spreadPages:'1'},style:{},
    querySelector:(selector)=>selector==='.manga-source'?source:null,
    get offsetWidth(){ return parseFloat(this.style.width); }};
}
let page=null;
const document={querySelector:()=>page};
function _applyCanvas(){ canvas++; }
function _clampPan(){}
function _applyPageHalf(){ halves++; }
${fitSection(doc)}
$layout
$wide
function show(pw,ph){
  page=makePage(pw,ph); ZOOM=1; ZOOM_REST=1; AUTO_ZOOM=null; PAN_X=0; PAN_Y=0;
  _layoutSource(page); _applyWidePolicy();
}
const close=(a,b,m)=>assert.ok(Math.abs(a-b)<1e-9,m+'：'+a+' ≠ '+b);

// 横向源页（1000×600）转 90°：显示成 240×400 的竖页，不是宽页。
show(1000,600);
assert.equal(page.__turns,1);
close(page.offsetWidth,240,'显示框是竖的');
assert.equal(_currentPageIsWide(),false,'显示成竖页的不算宽页');
assert.equal(ZOOM,1,'不自动放大（此前放大到 1000/240，上下被裁）');
assert.equal(AUTO_ZOOM,null);

// 竖向源页（600×1000）转 90°：显示成 667×400 的横页，是宽页。
show(600,1000);
close(page.offsetWidth,400*1000/600,'显示框是横的');
assert.equal(_currentPageIsWide(),true,'显示成横页的算宽页');
close(ZOOM,1000/page.offsetWidth,'自动放大到视口宽');
assert.deepEqual(AUTO_ZOOM,{from:1,to:ZOOM});
// 转过的页不分半（分半只在没旋转时做）。
assert.equal(halves,0);

// 270° 与 90° 同理；180° 不对调，朝向同源图。
USER_TURNS=3; show(1000,600); assert.equal(ZOOM,1,'270°：横向源页不放大');
USER_TURNS=2; show(1000,600); assert.equal(_currentPageIsWide(),true,'180°：朝向不变');
USER_TURNS=2; show(600,1000); assert.equal(_currentPageIsWide(),false);

// 宽页自动旋转走同一判据：被转成竖页的宽页不再同时被放大。
USER_TURNS=0; ROTATE_WIDE=true; show(1000,600);
assert.equal(page.__turns,1);
assert.equal(ZOOM,1,'自动旋转成竖页后不自动放大');

// 对照：不旋转时横向源页照旧是宽页；裁边后按裁出来的框判断。
ROTATE_WIDE=false; SPLIT_WIDE=false; show(1000,600);
close(ZOOM,1000/page.offsetWidth,'未旋转的宽页照常自动放大');
page=makePage(1000,600); page.__crop={x:300,y:0,width:400,height:600};
assert.equal(_currentPageIsWide(),false,'裁边后显示成竖页');
// 分半只认没转过的宽页。
SPLIT_WIDE=true; show(1000,600); assert.equal(halves,1,'未旋转的宽页分半');
''');
  });
}

String _jsString(String source) =>
    '"${source.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\r', '\\r').replaceAll('\n', '\\n')}"';

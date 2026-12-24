const assert = require('assert');
const {
  loadPopup,
  loadDictMedia,
  loadDefinition,
} = require('../../pages/_popup_dom_host.js');

function loadScript(kind) {
  const opts = {
    window: {
      flutter_inappwebview: {
        callHandler() {
          return Promise.resolve(null);
        },
      },
    },
  };
  return kind === 'definition' ? loadDefinition(opts) : loadPopup(opts);
}

const DICT = '故事ことわざの辞典';
const DICT_ENC = encodeURIComponent(DICT);

function testPopupHtmlImagesUseDictionaryMediaScheme() {
  const context = loadScript('popup');
  const html = '<div><img src="img/example.png"><link href="styles.css"></div>';
  const rewritten = context.rewriteDictLinks(html, DICT);

  assert.ok(
    rewritten.includes(
      `src="image://?dictionary=${DICT_ENC}&path=img%2Fexample.png"`,
    ),
    'img src not rewritten: ' + rewritten,
  );
  assert.ok(
    rewritten.includes(
      `href="dictmedia://styles.css?dictionary=${DICT_ENC}"`,
    ),
    'link href not rewritten: ' + rewritten,
  );
}

function testDefinitionHtmlImagesUseDictionaryMediaScheme() {
  const context = loadScript('definition');
  const html = '<p><img src="/media/figure.svg"></p>';
  const rewritten = context.rewriteDictLinks(html, DICT);

  assert.ok(
    rewritten.includes(
      `src="image://?dictionary=${DICT_ENC}&path=media%2Ffigure.svg"`,
    ),
    'img src not rewritten: ' + rewritten,
  );
}

function testStructuredImagesNormalizeDictionaryMediaPath() {
  const context = loadScript('popup');
  const rewritten = context.rewriteDictionaryMediaPath('.\\media\\figure.svg', DICT);

  assert.strictEqual(
    rewritten,
    `image://?dictionary=${DICT_ENC}&path=media%2Ffigure.svg`,
  );
}

function testExternalHtmlImagesRemainExternal() {
  const context = loadScript('popup');
  const html = '<img src="https://example.com/example.png"><img src="data:image/png;base64,abc">';
  const rewritten = context.rewriteDictLinks(html, 'dict');

  assert.equal(rewritten, html);
}

function testLinkHrefNormalized() {
  const context = loadScript('popup');
  const html = '<link href="./styles\\main.css">';
  const rewritten = context.rewriteDictLinks(html, DICT);

  assert.ok(
    rewritten.includes(
      `href="dictmedia://styles%2Fmain.css?dictionary=${DICT_ENC}"`,
    ),
    'link href with ./ prefix and backslash not normalized: ' + rewritten,
  );
  assert.ok(
    !rewritten.includes('.%2F'),
    'link href still contains ./ prefix: ' + rewritten,
  );
  assert.ok(
    !rewritten.includes('%5C'),
    'link href still contains backslash: ' + rewritten,
  );
}

function testDictMediaLoadedOnce() {
  const context = loadScript('popup');
  assert.strictEqual(typeof context.rewriteDictLinks, 'function');
  assert.strictEqual(typeof context.rewriteDictionaryMediaPath, 'function');
  assert.strictEqual(typeof context.constructDictCss, 'function');
}

// 拍板台 design-popup-svg-mono-tint：app 内 .svg 的 image:// 带 ink=<词条容器文字色>，
// 宿主（Dart DictionaryMediaRequest.finish）据此把单色 SVG 重涂；位图不带。
function testSvgMediaUrlsCarryInk() {
  const context = loadDictMedia({
    globals: { getComputedStyle: () => ({ color: 'rgb(255, 255, 255)' }) },
  });
  assert.strictEqual(
    context.rewriteDictionaryMediaPath('gaiji/a.svg', DICT),
    `image://?dictionary=${DICT_ENC}&path=${encodeURIComponent('gaiji/a.svg')}&ink=ffffff`,
  );
  assert.ok(!context.rewriteDictionaryMediaPath('a.png', DICT).includes('ink='));
}

testPopupHtmlImagesUseDictionaryMediaScheme();
testSvgMediaUrlsCarryInk();
testDefinitionHtmlImagesUseDictionaryMediaScheme();
testStructuredImagesNormalizeDictionaryMediaPath();
testExternalHtmlImagesRemainExternal();
testLinkHrefNormalized();
testDictMediaLoadedOnce();

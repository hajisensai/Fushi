// 书自带样式与阅读器设置的协调层：唯一扫书内 CSS 的地方。
//
// 阅读器的主题色、字号、字体都只写在 html / body 上靠继承下放，书给元素自己写了声明就把它
// 盖住。这里在装章时（首次排版之前）把书的样式表过一遍，交给两件事用：
//
//   字色（反馈 -qaLcrCGA8）：书写死的字色在当前纸色上看不清时换成看得清的颜色，其余作者颜色
//   原样保留。
//
// 模型：
//  - 每张作者样式表（<link> / <style> / @import）只过一次，结论记在 WeakMap 里；阅读器和引擎
//    自己的样式表（id 以 fushi / __fushi 开头，shadow root 里 data-role 不是 epub 的）不碰。
//  - 扫描结果是**与主题无关**的：带文字的元素各归一个「作者字色 + 作者底色」组，组号写在元素的
//    data-fushi-ink 属性上。换主题只按新纸色重算各组的结论、重写一张生成样式表，不再碰 DOM，
//    所以可逆、幂等；VN 逐屏克隆、无缝邻章在 light / shadow 之间搬家都带着这个属性走。
//  - 只改 color，不动盒模型，不引起重排。
(function() {
  if (window.__fushiAuthorStyles) return;

  var INK_ATTR = 'data-fushi-ink';
  // 正文与背景的 WCAG 对比度低于它算看不清（WCAG 对大字的下限）。
  var MIN_CONTRAST = 3;
  // 作者自己在白纸上就排得很淡的字（浅灰图注之类）不是主题造成的：只有纸色把对比度压到原来的
  // 这个比例以下才换。
  var THEME_LOSS = 0.75;
  var WHITE = [255, 255, 255, 1];
  var BLACK = [0, 0, 0, 1];
  // 探针色：只在扫描那一刻顶替阅读器给正文 / 注音 / 链接的字色，用来认出「没有作者声明、
  // 继承主题」的字。半透明 + 罕见分量，书里不会有。
  var PROBE_TEXT = 'rgba(1, 2, 3, 0.5)';
  var PROBE_LINK = 'rgba(3, 2, 1, 0.5)';

  // ── 作者样式表 ──
  var sheetInfo = new WeakMap();
  function isAuthorSheet(sheet) {
    var node = sheet.ownerNode;
    if (!node) return true;
    if (/^(?:__)?fushi/.test(node.id || '')) return false;
    var role = node.getAttribute && node.getAttribute('data-role');
    return !role || role === 'epub';
  }
  function rulesOf(sheet) {
    // 跨域外链样式表不给读 CSSOM：那一张保持原样。
    try { return sheet.cssRules; } catch (e) { return null; }
  }
  // 只给阅读器本来就强制接管的盒子（html / body 的字色与底色、链接字色）写的声明不算：
  // body { color: #111 } 几乎每本书都有，为它扫一遍整章没有意义。
  var OWNED_SUBJECT = /^(?:(?:html|body|a)(?![\w-])|:root|\.fushi-seamless-(?:html|body))(?:[.#][\w-]+)*(?::[\w-]+)?$/i;
  var INK_DECLARATION = /(?:^|[;\s])(?:color|background(?:-color|-image)?)\s*:/i;
  var BACKDROP_DECLARATION = /(?:^|[;\s])background(?:-color|-image)?\s*:/i;
  function noteInk(rule, info) {
    var text = rule.style.cssText;
    if (!INK_DECLARATION.test(text)) return;
    if (!/!\s*important/i.test(text) &&
        rule.selectorText.split(',').every(function(s) { return OWNED_SUBJECT.test(s.trim()); })) return;
    info.ink = true;
    if (BACKDROP_DECLARATION.test(text)) info.backdrop = true;
  }
  function visitRules(rules, info) {
    for (var i = 0; i < rules.length; i++) {
      var rule = rules[i];
      if (rule.styleSheet) {
        var imported = inspect(rule.styleSheet);
        info.ink = info.ink || imported.ink;
        info.backdrop = info.backdrop || imported.backdrop;
        continue;
      }
      if (typeof rule.selectorText === 'string' && rule.style) noteInk(rule, info);
      if (rule.cssRules && rule.cssRules.length) visitRules(rule.cssRules, info);
    }
  }
  function inspect(sheet) {
    var info = sheetInfo.get(sheet);
    if (info) return info;
    info = {ink: false, backdrop: false};
    sheetInfo.set(sheet, info);
    var rules = rulesOf(sheet);
    if (rules) visitRules(rules, info);
    return info;
  }
  function inspectAll(root) {
    var out = [];
    var sheets = root.styleSheets;
    for (var i = 0; i < sheets.length; i++) {
      if (!isAuthorSheet(sheets[i])) continue;
      var info = inspect(sheets[i]);
      out.push(info);
    }
    return out;
  }

  // ── 颜色 ──
  function parseColor(text) {
    var m = /^rgba?\(([^)]+)\)$/.exec(text);
    if (m) {
      var p = m[1].split(/[\s,\/]+/);
      return [Number(p[0]), Number(p[1]), Number(p[2]), p.length > 3 ? Number(p[3]) : 1];
    }
    m = /^color\(srgb ([^)]+)\)$/.exec(text);
    if (!m) return null;
    var q = m[1].split(/[\s\/]+/);
    return [Number(q[0]) * 255, Number(q[1]) * 255, Number(q[2]) * 255, q.length > 3 ? Number(q[3]) : 1];
  }
  function over(top, below) {
    var a = top[3];
    return [0, 1, 2].map(function(i) { return top[i] * a + below[i] * (1 - a); }).concat(1);
  }
  function luminance(c) {
    var v = [0, 1, 2].map(function(i) {
      var s = c[i] / 255;
      return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
    });
    return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2];
  }
  // 字色（可半透明）落在不透明底色上的 WCAG 对比度。
  function contrast(ink, paper) {
    var a = luminance(over(ink, paper));
    var b = luminance(paper);
    return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
  }
  function css(c) {
    return 'rgba(' + c.slice(0, 3).map(Math.round).join(', ') + ', ' + c[3] + ')';
  }

  // ── 分组 ──
  // 组：ink = 作者字色（null = 继承主题正文色）；layers = 自下而上叠在纸上的作者底色（opaque =
  // 最底下那层不透明，整叠与主题无关）；link = 在链接里面。
  var groups = [];
  var groupIndex = Object.create(null);
  function groupOf(ink, background, link) {
    var key = (ink ? ink.join() : 'theme') + '|' + background.key + '|' + (link ? 'a' : '');
    if (groupIndex[key] === undefined) {
      groupIndex[key] = groups.length;
      groups.push({ink: ink, layers: background.layers, opaque: background.opaque, link: link});
    }
    return groupIndex[key];
  }

  var PAPER = {key: '', layers: [], opaque: false};
  // null = 有背景图，底下是什么颜色不知道，不动那里的字。
  function backgroundsUnder(content, backdrops) {
    if (!backdrops) return function() { return PAPER; };
    var known = new Map();
    return function backgroundOf(el) {
      if (!el || el === content) return PAPER;
      if (known.has(el)) return known.get(el);
      var cs = getComputedStyle(el);
      var fill = parseColor(cs.backgroundColor);
      var out;
      if (cs.backgroundImage && cs.backgroundImage !== 'none') out = null;
      else if (!fill) out = null;
      else if (fill[3] >= 1) out = {key: fill.join(), layers: [fill], opaque: true};
      else {
        out = backgroundOf(el.parentElement);
        if (out && fill[3] > 0) {
          out = {key: out.key + ';' + fill.join(), layers: out.layers.concat([fill]), opaque: out.opaque};
        }
      }
      known.set(el, out);
      return out;
    };
  }
  // <mark> 的黄底是浏览器自带的，不在任何样式表里。
  var INLINE_BACKDROP = 'mark, [style*="background" i], [bgcolor], [background]';
  var INLINE_INK = '[style*="color" i], [color], ' + INLINE_BACKDROP;
  var NOT_TEXT = {script: 1, style: 1, noscript: 1, template: 1, title: 1, textarea: 1};
  function contentOf(root) {
    return root === document ? document.body : root.querySelector('.fushi-seamless-body');
  }
  // 给带文字的元素归组。探针样式表在场时读计算样式，读完拿掉：同一个任务里完成，不出画面。
  function survey(root, content, backdrops) {
    // 重扫（样式表晚到）时，先收起上一次的结论。
    var generated = root.querySelector('#__fushi-author-ink');
    if (generated) generated.disabled = true;
    content.querySelectorAll('[' + INK_ATTR + ']').forEach(function(el) { el.removeAttribute(INK_ATTR); });
    var probe = document.createElement('style');
    probe.setAttribute('data-role', 'probe');
    probe.id = '__fushi-author-probe';
    // 选择器与阅读器自己给这几处定色的规则逐一对应，所以与作者规则的胜负关系也一样。
    probe.textContent = '*{transition:none!important}' +
      (root === document ? 'html,body' : '.fushi-seamless-html,.fushi-seamless-body') +
      '{color:' + PROBE_TEXT + '!important}' +
      'ruby>rt,ruby>rtc{color:' + PROBE_TEXT + '}' +
      'a{color:' + PROBE_LINK + '!important}';
    (root === document ? document.head : root).appendChild(probe);
    var backgroundOf = backgroundsUnder(content, backdrops);
    var themed = getComputedStyle(content).color;
    var link = PROBE_LINK;
    var marks = [];
    var seen = new Set();
    function visit(el) {
      if (!el || seen.has(el)) return;
      seen.add(el);
      if (NOT_TEXT[el.localName] || el.namespaceURI === 'http://www.w3.org/2000/svg') return;
      var color = getComputedStyle(el).color;
      if (color === link) return;
      var background = backgroundOf(el);
      if (!background) return;
      var ink = null;
      if (color !== themed) {
        ink = parseColor(color);
        // 字色底色都是作者定的：对比度与主题无关，是作者的安排。
        if (!ink || background.opaque) return;
      } else if (background === PAPER) return;
      marks.push([el, groupOf(ink, background, !!el.closest('a'))]);
    }
    var walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT);
    for (var node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.parentElement !== content && /\S/.test(node.data)) visit(node.parentElement);
    }
    // 列表项的圆点 / 序号跟 <li> 自己的字色走，<li> 里可能没有直属文字。
    var items = content.querySelectorAll('li');
    for (var i = 0; i < items.length; i++) visit(items[i]);
    probe.remove();
    if (generated) generated.disabled = false;
    marks.forEach(function(m) { m[0].setAttribute(INK_ATTR, String(m[1])); });
  }

  // ── 按当前主题下结论 ──
  function stack(layers, paper) {
    return layers.reduce(function(below, layer) { return over(layer, below); }, paper);
  }
  // 这一组该换成什么字色；null = 作者的颜色看得清，不换。
  function replacementFor(group, theme) {
    var paper = stack(group.layers, theme.paper);
    if (group.ink) {
      var now = contrast(group.ink, paper);
      if (now >= MIN_CONTRAST) return null;
      if (now >= THEME_LOSS * contrast(group.ink, stack(group.layers, WHITE))) return null;
    } else if (contrast(theme.text, paper) >= MIN_CONTRAST) return null;
    // 链接里的字跟链接色走。
    if (group.link) return 'inherit';
    if (!group.layers.length || contrast(theme.text, paper) >= MIN_CONTRAST) return css(theme.text);
    // 主题字色落在作者底色上也看不清（深色主题的浅字压在书自带的浅色块上）：用纸色，再不行用黑白。
    if (contrast(theme.paper, paper) >= 4.5) return css(theme.paper);
    return css(contrast(BLACK, paper) >= contrast(WHITE, paper) ? BLACK : WHITE);
  }
  // 查词 / 有声书当前句正亮着的 ruby 与 wrapper 由阅读器定色；:not(#…) 只用来压过书里带
  // !important 和 id 的声明。
  var INK_GUARD = ':not(#fushi-ink):not(.fushi-selection-ruby-active):not(.fushi-sentence-audio-ruby-active)' +
    ':not(.fushi-sentence-audio-active):not(.fushi-dict-highlight)';
  function inkCss() {
    var body = getComputedStyle(document.body);
    var text = parseColor(body.color);
    var paper = parseColor(body.backgroundColor);
    if (!text || !paper) return '';
    var theme = {text: text, paper: over(paper, WHITE)};
    var out = '';
    groups.forEach(function(group, i) {
      var color = replacementFor(group, theme);
      if (!color) return;
      var target = '[' + INK_ATTR + '="' + i + '"]' + INK_GUARD;
      out += target + '{color:' + color + '!important}' +
        // SRT / VTT 合成书的当前句：设了自定义字色时让给它（见 ReaderContentStyles._plainCueActiveCss）。
        target + '.fushi-active{color:var(--fushi-plain-cue-text-color,' + color + ')!important}';
    });
    return out;
  }

  // ── 生成样式表：每个根（文档 + 各邻章的 shadow root）一份 ──
  var roots = [];
  function writeSheet(root, id, text) {
    var parent = root === document ? document.head : root;
    var el = parent.querySelector('#' + id);
    if (!el) {
      if (!text) return;
      el = document.createElement('style');
      el.id = id;
      el.setAttribute('data-role', 'author');
      parent.appendChild(el);
    }
    if (el.textContent !== text) el.textContent = text;
  }
  function refresh() {
    roots = roots.filter(function(root) { return root === document || root.host.isConnected; });
    if (!groups.length) return;
    var text = inkCss();
    roots.forEach(function(root) { writeSheet(root, '__fushi-author-ink', text); });
  }
  // 根里的作者样式表变了、正文没变（正文带着组号搬家）时用。
  function restyle(root) {
    inspectAll(root);
    if (roots.indexOf(root) < 0) roots.push(root);
    refresh();
  }
  // 内联的 !important 样式表压不过，归了组也换不掉。摘掉它，内联声明仍然赢过书里所有普通声明。
  function relaxInline(content) {
    var styled = content.querySelectorAll('[style*="important" i]');
    for (var i = 0; i < styled.length; i++) {
      var style = styled[i].style;
      if (style.getPropertyPriority('color')) style.setProperty('color', style.getPropertyValue('color'), '');
    }
  }
  // 新装进一章正文时用：过样式表、扫正文、写生成样式表。
  function adopt(root) {
    var content = contentOf(root);
    if (!content) return;
    var sheets = inspectAll(root);
    if (sheets.some(function(info) { return info.ink; }) || content.querySelector(INLINE_INK)) {
      survey(root, content, sheets.some(function(info) { return info.backdrop; }) ||
        !!content.querySelector(INLINE_BACKDROP));
      relaxInline(content);
    }
    restyle(root);
  }
  window.__fushiAuthorStyles = {adopt: adopt, restyle: restyle, refresh: refresh};

  adopt(document);
  // 引擎装上时还没下载完的外链样式表：到了再过一遍（各 mode 首次排版在 window load，更晚）。
  document.addEventListener('load', function(e) {
    if (e.target && e.target.localName === 'link' && isAuthorSheet({ownerNode: e.target})) adopt(document);
  }, true);
  // 换主题 / 改设置都是改写阅读器样式表（各 mode 的 beginStyleReanchor，或 Dart 直接换），
  // 观察它本身就覆盖全部路径；回调在同一帧绘制之前。
  if (document.head) {
    new MutationObserver(function(records) {
      var hit = records.some(function(r) {
        var el = r.target.nodeType === 3 ? r.target.parentNode : r.target;
        if (el && el.id === 'fushi-reader-style') return true;
        return Array.prototype.some.call(r.addedNodes, function(n) { return n.id === 'fushi-reader-style'; });
      });
      if (hit) refresh();
    }).observe(document.head, {childList: true, characterData: true, subtree: true});
  }
})();

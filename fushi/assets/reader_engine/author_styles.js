// 书自带样式与阅读器设置的协调层：唯一扫书内 CSS 的地方。
//
// 阅读器的主题色、字号、字体都只写在 html / body 上靠继承下放，书给元素自己写了声明就把它
// 盖住。这里在装章时（首次排版之前）把书的样式表过一遍，交给两件事用：
//
//   字色（反馈 -qaLcrCGA8）：书写死的字色在当前纸色上看不清时换成看得清的颜色，其余作者颜色
//   原样保留。
//   字号 / 行高 / 字体（反馈 faNr7qYulV、y638RgXk6b）：书写死的绝对字号乘上用户字号的倍率，标题
//   与正文的大小关系不变；行高倍率与正文字体只在关掉「优先书籍样式」时下发。
//
// 模型：
//  - 每张作者样式表（<link> / <style> / @import）只过一次，结论记在 WeakMap 里；阅读器和引擎
//    自己的样式表（id 以 fushi / __fushi 开头，shadow root 里 data-role 不是 epub 的）不碰。
//  - 排版声明改写成「原值 × 变量」，变量由 ReaderContentStyles 写在 :root 上，所以改字号 / 行高 /
//    字体只换变量，不再碰书的样式；改过的声明带着变量名，重复过一遍不会再乘。
//  - 扫描结果是**与主题无关**的：带文字的元素各归一个「作者字色 + 作者底色」组，组号写在定下
//    这个颜色的元素（自己声明了字色或底色的那层，不是每个继承它的后代）的 data-fushi-ink 上，
//    后代照常继承：查词 / 有声书高亮、注音定色这些阅读器写在中间层的颜色才传得下去。「继承」
//    以外层换色后它跟不跟着变为准，不看颜色相不相等：内外层各写一遍同样的黑色时，内层是自己
//    定的，也要归组。换主题只按新纸色重算各组的结论、重写一张生成样式表，不再碰 DOM，
//    所以可逆、幂等；VN 逐屏克隆、无缝邻章在 light / shadow 之间搬家都带着这个属性走。
//  - 哪些文字算正文、怎么走一遍正文，这里不自己判：活动章读章内文本索引（R.documentText，开章
//    只走一趟），邻章走 fushiSelection.bodyTextWalker；注音不在正文序列里，按元素另补。
//  - 换色只改 color，不动盒模型，不引起重排。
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
  // 探针色：只在扫描那一刻顶替阅读器给正文 / 链接 / 注音的字色，用来认出「没有作者声明、
  // 继承主题」的字。半透明 + 罕见分量，书里不会有。
  var PROBE_TEXT = 'rgba(1, 2, 3, 0.5)';
  var PROBE_LINK = 'rgba(3, 2, 1, 0.5)';
  var PROBE_RUBY = 'rgba(2, 3, 1, 0.5)';
  // 临时给外层换上的字色，看里面的元素跟不跟着变（见 declaresOwnInk）。
  var PROBE_OUTER = 'rgba(3, 1, 2, 0.5)';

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
  var COLOR_DECLARATION = /(?:^|[;\s])color\s*:/i;
  var BACKDROP_DECLARATION = /(?:^|[;\s])background(?:-color|-image)?\s*:/i;
  function noteInk(rule, info, nested) {
    var text = rule.style.cssText;
    if (!INK_DECLARATION.test(text)) return;
    if (!/!\s*important/i.test(text) &&
        rule.selectorText.split(',').every(function(s) { return OWNED_SUBJECT.test(s.trim()); })) return;
    info.ink = true;
    if (BACKDROP_DECLARATION.test(text)) info.backdrop = true;
    // 嵌套规则的选择器离开外层规则就没有意义，按「谁都可能命中」算。
    if (COLOR_DECLARATION.test(text)) info.colored.push(nested ? '*' : rule.selectorText);
  }
  function visitRules(rules, info, nested) {
    for (var i = 0; i < rules.length; i++) {
      var rule = rules[i];
      if (rule.type === 5) {
        info.faces.push(familyName(rule.style.getPropertyValue('font-family')));
        continue;
      }
      if (rule.styleSheet) {
        var imported = inspect(rule.styleSheet);
        info.faces = info.faces.concat(imported.faces);
        info.type = info.type.concat(imported.type);
        imported.type = [];
        info.ink = info.ink || imported.ink;
        info.backdrop = info.backdrop || imported.backdrop;
        info.colored = info.colored.concat(imported.colored);
        continue;
      }
      if (typeof rule.selectorText === 'string' && rule.style) {
        noteInk(rule, info, nested);
        if (declaresType(rule.style)) info.type.push(rule);
      }
      if (rule.cssRules && rule.cssRules.length) visitRules(rule.cssRules, info, nested || typeof rule.selectorText === 'string');
    }
  }
  function inspect(sheet) {
    var info = sheetInfo.get(sheet);
    if (info) return info;
    info = {ink: false, backdrop: false, colored: [], faces: [], type: []};
    sheetInfo.set(sheet, info);
    var rules = rulesOf(sheet);
    if (rules) visitRules(rules, info);
    return info;
  }
  function inspectAll(root, content) {
    var out = [];
    var faces = Object.create(null);
    var sheets = root.styleSheets;
    for (var i = 0; i < sheets.length; i++) {
      if (!isAuthorSheet(sheets[i])) continue;
      var info = inspect(sheets[i]);
      info.faces.forEach(function(name) { faces[name] = true; });
      out.push(info);
    }
    // 书自带哪些字体要全部过完才知道，所以改写放在后面。
    out.forEach(function(info) {
      info.type.forEach(function(rule) { scaleRule(rule, root, content, faces); });
      info.type = [];
    });
    scaleInline(content, faces);
    return out;
  }

  // ── 字号 / 行高 / 字体 ──
  var FONT_SCALE = 'var(--fushi-font-scale, 1)';
  var LINE_SCALE = 'var(--fushi-line-scale, 1)';
  var BOOK_FONT = 'var(--fushi-book-font-prefix,) ';
  // font-size 关键字的绝对大小（medium = 16px，css-fonts-4 的对照表）。
  var KEYWORD_PX = {'xx-small': 9, 'x-small': 10, small: 13, medium: 16, large: 18,
    'x-large': 24, 'xx-large': 32, 'xxx-large': 48};
  var CSS_WIDE = /^(?:inherit|initial|unset|revert|revert-layer)$/i;
  var ABSOLUTE_LENGTH = /-?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?(?:px|pt|pc|in|cm|mm|q|[sld]?v(?:w|h|i|b|min|max))(?![\w%])/gi;
  function familyName(text) { return text.trim().replace(/^["']|["']$/g, '').toLowerCase(); }
  function firstFamily(list) { return familyName(/^\s*(?:"[^"]*"|'[^']*'|[^,]*)/.exec(list)[0]); }
  function declaresType(style) {
    return !!(style.getPropertyValue('font-size') || style.getPropertyValue('line-height') ||
      style.getPropertyValue('font-family'));
  }
  function scaleLengths(text) {
    return text.replace(ABSOLUTE_LENGTH, function(length) { return '(' + length + ' * ' + FONT_SCALE + ')'; });
  }
  // rem 和根元素自己的 % / em 都以浏览器默认字号为基准，对阅读器来说同样是写死的。
  function scaledFontSize(value, onRoot) {
    var keyword = KEYWORD_PX[value.toLowerCase()];
    if (keyword) return 'calc(' + keyword + 'px * ' + FONT_SCALE + ')';
    if (onRoot && /^[\d.]+(?:%|r?em)$/i.test(value)) return 'calc(' + value + ' * ' + FONT_SCALE + ')';
    var scaled = scaleLengths(value);
    return scaled === value ? null : 'calc(' + scaled + ')';
  }
  function scaledLineHeight(value) {
    return value === 'normal' ? null : 'calc(' + scaleLengths(value) + ' * ' + LINE_SCALE + ')';
  }
  // 用户的字体排在书的字体前面，书的字体留作逐字回退：用户字体里没有的字（外字、私用区）仍由
  // 书自带的字体画。等宽与数学字体是内容的一部分，不换。
  function prefixedFamily(value) {
    return /(?:^|,)\s*(?:ui-)?(?:monospace|math)\s*(?:,|$)/i.test(value) ? null : BOOK_FONT + value;
  }
  function scaleDeclarations(style, onRoot, keepFamily) {
    function apply(name, scaled) {
      var value = style.getPropertyValue(name);
      if (!value || value.indexOf('var(') >= 0 || CSS_WIDE.test(value)) return;
      var next = scaled(value);
      if (next) style.setProperty(name, next, style.getPropertyPriority(name));
    }
    apply('font-size', function(value) { return scaledFontSize(value, onRoot); });
    apply('line-height', scaledLineHeight);
    if (!keepFamily) apply('font-family', prefixedFamily);
  }
  // 书自带字体只用在零星一两个字上：是拿专门的字体画生僻字，码位可能是借用的，换字体就换了字。
  function isGaijiText(el) { return Array.from(el.textContent.trim()).length <= 2; }
  function isGaijiRule(rule, content, faces) {
    if (!faces[firstFamily(rule.style.getPropertyValue('font-family'))]) return false;
    var hit = queryAll(content, rule.selectorText);
    return hit.length > 0 && Array.prototype.every.call(hit, isGaijiText);
  }
  function queryAll(content, selector) {
    try { return content.querySelectorAll(selector); } catch (e) { return []; }
  }
  function matchesRoot(root, selector) {
    if (root !== document) return false;
    try { return document.documentElement.matches(selector); } catch (e) { return false; }
  }
  function scaleRule(rule, root, content, faces) {
    scaleDeclarations(rule.style, matchesRoot(root, rule.selectorText), isGaijiRule(rule, content, faces));
  }
  function scaleInline(content, faces) {
    var styled = content.querySelectorAll('[style*="font" i], [style*="line-height" i]');
    for (var i = 0; i < styled.length; i++) {
      var style = styled[i].style;
      scaleDeclarations(style, false,
        !!faces[firstFamily(style.getPropertyValue('font-family'))] && isGaijiText(styled[i]));
    }
    var faced = content.querySelectorAll('font[face]');
    for (var j = 0; j < faced.length; j++) {
      var face = faced[j].getAttribute('face');
      if (faced[j].style.fontFamily || (faces[firstFamily(face)] && isGaijiText(faced[j]))) continue;
      faced[j].style.fontFamily = prefixedFamily(face) || face;
    }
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

  // ── 阅读器的注音定色规则 ──
  // ReaderContentStyles 恒下发那一条（带标记属性 --fushi-ruby-ink），里面有没有 color 看主题：
  // 自定义主题有注音色，预设纸色与墨水屏没有。选择器和层叠位置都以它本身为准，不另抄一份。
  function rubyRuleOf(root) {
    var sheets = root.styleSheets;
    for (var i = 0; i < sheets.length; i++) {
      var rules = isAuthorSheet(sheets[i]) ? null : rulesOf(sheets[i]);
      for (var j = 0; rules && j < rules.length; j++) {
        if (rules[j].style && rules[j].style.getPropertyValue('--fushi-ruby-ink')) return rules[j];
      }
    }
    return null;
  }
  // 注音元素连同里面的元素；标签判据在 selection.js。
  function annotationElements(content) {
    var out = [];
    content.querySelectorAll(window.fushiSelection.rubyAnnotationSelector).forEach(function(el) {
      out.push(el);
      el.querySelectorAll('*').forEach(function(inner) { out.push(inner); });
    });
    return out;
  }
  // 主题有注音色时由阅读器定色的那些元素（作者没有用更强的规则给它定色）。
  function readerColoredNotes(notes, rule) {
    var owned = new Set();
    if (!rule || !notes.length) return owned;
    rule.style.setProperty('color', PROBE_RUBY);
    notes.forEach(function(el) { if (getComputedStyle(el).color === PROBE_RUBY) owned.add(el); });
    return owned;
  }

  // ── 分组 ──
  // 组：
  //   ink     作者字色（null = 继承主题正文色）
  //   layers  自下而上叠在纸上的作者底色（null = 有背景图，底下什么颜色不知道）；opaque = 最底下
  //           那层不透明，整叠与主题无关
  //   link    在链接里面
  //   pin     字色是从外层继承来的、底色却是自己的：外层换了色，这里不换就得把原色写明
  //   note    主题有注音色时由阅读器定色的注音；没有时按 ink 判断
  //   quiet   note 之中没有自己颜色的：主题没有注音色时跟着外层走，不必下结论
  var groups = [];
  var groupIndex = Object.create(null);
  function groupOf(group) {
    var key = JSON.stringify(group);
    if (groupIndex[key] === undefined) {
      groupIndex[key] = groups.length;
      groups.push(group);
    }
    return groupIndex[key];
  }

  var PAPER = {layers: [], opaque: false};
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
      else if (fill[3] >= 1) out = {layers: [fill], opaque: true};
      else {
        out = backgroundOf(el.parentElement);
        if (out && fill[3] > 0) {
          out = {layers: out.layers.concat([fill]), opaque: out.opaque};
        }
      }
      known.set(el, out);
      return out;
    };
  }
  // <mark> 的黄底是浏览器自带的，不在任何样式表里。
  var INLINE_BACKDROP = 'mark, [style*="background" i], [bgcolor], [background]';
  var INLINE_INK = '[style*="color" i], [color], ' + INLINE_BACKDROP;
  function contentOf(root) {
    return root === document ? document.body : root.querySelector('.fushi-seamless-body');
  }
  function bodyTextNodes(root, content) {
    if (root === document) return window.__fushiReaderCore.documentText.index().all;
    var out = [];
    var walker = window.fushiSelection.bodyTextWalker(content);
    for (var node = walker.nextNode(); node; node = walker.nextNode()) out.push(node);
    return out;
  }
  // 这个元素有没有可能自己定了字色：命中书里写字色的规则、带内联 / 属性颜色，或浏览器自带
  // （<mark>）。都没有的必然是继承，不必上探针；大多数书到这里就没有剩下的了。
  function mayDeclareInk(sheets) {
    var selector = sheets.reduce(function(all, info) { return all.concat(info.colored); }, [INLINE_INK]).join(',');
    try { document.documentElement.matches(selector); } catch (e) { selector = '*'; }
    return function(el) { return el.matches(selector); };
  }
  // 字色与外层相同的元素里，哪些是自己又写了一遍、而不是继承来的：给外层换上探针色，没跟着变的
  // 就是。外层自己也在待查之列时，它顶着探针色就看不出它跟不跟，所以按层数的奇偶分两趟；样式
  // 重算最多两次，与嵌套多深无关。
  function declaresOwnInk(sameInk) {
    var level = new Map();
    function levelOf(el) {
      if (!sameInk.has(el)) return 1;
      if (!level.has(el)) level.set(el, 1 - levelOf(el.parentElement));
      return level.get(el);
    }
    var declared = new Set();
    [0, 1].forEach(function(turn) {
      var batch = Array.from(sameInk).filter(function(el) { return levelOf(el) === turn; });
      var outers = new Set(batch.map(function(el) { return el.parentElement; }));
      outers.forEach(function(el) { el.setAttribute(INK_ATTR, 'probe'); });
      batch.forEach(function(el) { if (getComputedStyle(el).color !== PROBE_OUTER) declared.add(el); });
      outers.forEach(function(el) { el.removeAttribute(INK_ATTR); });
    });
    return declared;
  }
  // 给带文字的元素归组。探针样式表在场时读计算样式，读完拿掉：同一个任务里完成，不出画面。
  function survey(root, content, backdrops, sheets) {
    // 重扫（样式表晚到）时，先收起上一次的结论。
    var generated = root.querySelector('#__fushi-author-ink');
    if (generated) generated.disabled = true;
    content.querySelectorAll('[' + INK_ATTR + ']').forEach(function(el) { el.removeAttribute(INK_ATTR); });
    var probe = document.createElement('style');
    probe.setAttribute('data-role', 'probe');
    probe.id = '__fushi-author-probe';
    // 选择器与阅读器自己给正文、链接定色的规则对应，与作者规则的胜负关系也一样；注音直接借用
    // 阅读器那条规则本身。
    probe.textContent = '*{transition:none!important}' +
      (root === document ? 'html,body' : '.fushi-seamless-html,.fushi-seamless-body') +
      '{color:' + PROBE_TEXT + '!important}' +
      'a{color:' + PROBE_LINK + '!important}' +
      // 与生成样式表里真正换色的规则同一个形状：探针换得动的，换色才换得动。
      inkTarget('probe') + '{color:' + PROBE_OUTER + '!important}';
    (root === document ? document.head : root).appendChild(probe);
    var rubyRule = rubyRuleOf(root);
    var rubyInk = rubyRule && rubyRule.style.getPropertyValue('color');
    var notes = annotationElements(content);
    var owned = readerColoredNotes(notes, rubyRule);
    // 往下读的都是主题没有注音色时的颜色；有注音色时归阅读器管的那些记在 owned 里。
    if (rubyRule) rubyRule.style.removeProperty('color');
    var backgroundOf = backgroundsUnder(content, backdrops);
    var colors = new Map();
    function colorOf(el) {
      if (!colors.has(el)) colors.set(el, getComputedStyle(el).color);
      return colors.get(el);
    }
    var themed = colorOf(content);
    var targets = [];
    bodyTextNodes(root, content).forEach(function(node) {
      if (/\S/.test(node.data)) targets.push(node.parentElement);
    });
    // 列表项的圆点 / 序号跟 <li> 自己的字色走，<li> 里可能没有直属文字。
    targets = targets.concat(notes, Array.from(content.querySelectorAll('li')));
    // 字色、底色一次读齐再换探针色，免得来回触发样式重算。继承主题色的不用查：书写不出探针色。
    var sameInk = new Set();
    var mayDeclare = mayDeclareInk(sheets);
    var seen = new Set([content]);
    targets.forEach(function(el) {
      for (; !seen.has(el); el = el.parentElement) {
        seen.add(el);
        backgroundOf(el);
        var color = colorOf(el);
        if (color !== themed && color !== PROBE_LINK && color === colorOf(el.parentElement) &&
            mayDeclare(el)) sameInk.add(el);
      }
    });
    var declared = declaresOwnInk(sameInk);
    var marks = [];
    // 元素 → 它的字色是不是由某个归了组的元素（自己或外层）定的。
    var visited = new Map([[content, false]]);
    function visit(el) {
      if (!visited.has(el)) visited.set(el, classify(el));
      return visited.get(el);
    }
    function classify(el) {
      if (el.localName === 'textarea' || el.namespaceURI === 'http://www.w3.org/2000/svg') return false;
      var color = colorOf(el);
      if (color === PROBE_LINK) return false;
      var background = backgroundOf(el);
      var note = owned.has(el);
      function mark(ink, pin, quiet) {
        marks.push([el, groupOf({ink: ink, layers: background && background.layers,
          opaque: !!background && background.opaque, link: !!el.closest('a'), pin: pin, note: note, quiet: quiet})]);
      }
      var ink = color === themed ? null : parseColor(color);
      if (!ink && color !== themed) return false;
      var follows = color === colorOf(el.parentElement) && !declared.has(el);
      var inherited = follows && visit(el.parentElement);
      if (follows && background === backgroundOf(el.parentElement)) {
        // 阅读器的注音色落在作者的底色上仍要看得清。
        if (note && background && background !== PAPER) mark(ink, false, true);
        return inherited;
      }
      // 字色底色都是作者定的、或底下是图：是作者的安排，外层不动它就不用管。
      var settled = !background || (ink ? background.opaque : background === PAPER);
      if (settled && !inherited && !note) return false;
      mark(ink, inherited, false);
      return true;
    }
    targets.forEach(visit);
    probe.remove();
    if (rubyInk) rubyRule.style.setProperty('color', rubyInk);
    if (generated) generated.disabled = false;
    marks.forEach(function(m) { m[0].setAttribute(INK_ATTR, String(m[1])); });
  }

  // ── 按当前主题下结论 ──
  function stack(layers, paper) {
    return layers.reduce(function(below, layer) { return over(layer, below); }, paper);
  }
  // 这一组的字现在看得清（或本来就不归主题管）。
  function readable(group, paper, theme) {
    if (!paper) return true;
    if (!group.ink) return contrast(theme.text, paper) >= MIN_CONTRAST;
    if (group.opaque) return true;
    var now = contrast(group.ink, paper);
    return now >= MIN_CONTRAST || now >= THEME_LOSS * contrast(group.ink, stack(group.layers, WHITE));
  }
  // 这一组该换成什么字色；null = 不用写，保持现有的颜色。
  function replacementFor(group, theme) {
    var paper = group.layers && stack(group.layers, theme.paper);
    if (group.note && theme.ruby) {
      // 注音色落在纸上是主题自己的搭配，只看它被作者的底色弄成什么样。
      if (!paper || !group.layers.length) return null;
      var ruby = contrast(theme.ruby, paper);
      if (ruby >= MIN_CONTRAST || ruby >= THEME_LOSS * contrast(theme.ruby, theme.paper)) return null;
      if (group.ink && contrast(group.ink, paper) >= MIN_CONTRAST) return css(group.ink);
    } else if (group.quiet) return null;
    else if (readable(group, paper, theme)) return group.pin ? css(group.ink || theme.text) : null;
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
  function inkTarget(group) { return '[' + INK_ATTR + '="' + group + '"]' + INK_GUARD; }
  function inkCss() {
    var body = getComputedStyle(document.body);
    var text = parseColor(body.color);
    var paper = parseColor(body.backgroundColor);
    if (!text || !paper) return '';
    var rubyRule = rubyRuleOf(document);
    var theme = {text: text, paper: over(paper, WHITE),
      ruby: rubyRule && parseColor(rubyRule.style.getPropertyValue('color'))};
    var out = '';
    groups.forEach(function(group, i) {
      var color = replacementFor(group, theme);
      if (!color) return;
      var target = inkTarget(i);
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
    inspectAll(root, contentOf(root));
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
    var sheets = inspectAll(root, content);
    if (sheets.some(function(info) { return info.ink; }) || content.querySelector(INLINE_INK)) {
      relaxInline(content);
      survey(root, content, sheets.some(function(info) { return info.backdrop; }) ||
        !!content.querySelector(INLINE_BACKDROP), sheets);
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

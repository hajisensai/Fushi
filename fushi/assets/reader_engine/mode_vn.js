window.__fushiShells.vn = function(C) {
var R = window.__fushiReaderCore;
var P = window.__fushiReaderParts;
  var _fushiImageReveal = R.imageReveal(C);
  var _fushiBlurImage = _fushiImageReveal.blur;

(function(global) {
  'use strict';
  // VN keeps its own block-image promotion because it renders one cloned
  // screen at a time. Spoiler/reveal identity is shared with paginated and
  // continuous mode through `_fushiBlurImage` above.
  function setupReaderImage(element) {
    if (C.blurImages && element && element.classList &&
        element.classList.contains('block-img')) {
      _fushiBlurImage(element);
    }
    return element;
  }
  function setupReaderImages(scope) {
    if (!scope || !scope.querySelectorAll) return [];
    var images = Array.from(scope.querySelectorAll(
      'img.block-img, svg.block-img'));
    if (C.blurImages) images.forEach(_fushiBlurImage);
    return images;
  }
  global.fushiReaderMediaSemantics = {
    setupReaderImage: setupReaderImage,
    setupReaderImages: setupReaderImages
  };
})(window);
(function(global) {
  'use strict';

  var TEXT_NODE = 3;
  var ELEMENT_NODE = 1;
  var DOCUMENT_FRAGMENT_NODE = 11;
  var mediaTags = new Set(['img', 'svg', 'image', 'video', 'canvas', 'audio', 'picture', 'figure', 'table', 'iframe', 'object', 'embed']);

  function tagName(node) {
    return node && node.nodeType === ELEMENT_NODE ? String(node.tagName || '').toLowerCase() : '';
  }

  function childrenOf(node) {
    return Array.from(node && node.childNodes ? node.childNodes : []);
  }

  // 文本语义只在 core 写一次（R.textSemantics），与分页 / 连续同一份白名单。
  function textSemantics() {
    return R.textSemantics;
  }

  function normalizeText(text) {
    return textSemantics().normalizeText(text);
  }

  function countChars(text) {
    return textSemantics().countChars(text);
  }

  function countRawChars(text) {
    return textSemantics().countRawChars(text);
  }

  function isMatchableChar(char) {
    return textSemantics().isMatchableChar(char);
  }

  function ownIdsForNode(node) {
    var ids = new Set();
    if (node && node.nodeType === ELEMENT_NODE) {
      var id = node.getAttribute && node.getAttribute('id');
      if (id) ids.add(id);
      var name = node.getAttribute && node.getAttribute('name');
      if (name) ids.add(name);
    }
    return ids;
  }

  function mergeIds(into, from) {
    (from || new Set()).forEach(function(id) { into.add(id); });
    return into;
  }

  function hasClass(node, className) {
    if (!node || node.nodeType !== ELEMENT_NODE) return false;
    if (node.classList && node.classList.contains) return node.classList.contains(className);
    var value = node.getAttribute && node.getAttribute('class');
    return String(value || '').split(/\s+/).indexOf(className) >= 0;
  }

  function hasMeaningfulText(node) {
    return !!String(node && node.textContent || '').trim();
  }

  function hasOwnMeaningfulText(node) {
    return childrenOf(node).some(function(child) {
      return child.nodeType === TEXT_NODE && !!String(child.textContent || '').trim();
    });
  }

  function hasMeaningfulTextOutsideChild(node, childOnMediaPath) {
    return childrenOf(node).some(function(child) {
      return child !== childOnMediaPath && hasMeaningfulText(child);
    });
  }

  function isTextMediaContextRoot(node) {
    var tag = tagName(node);
    return [
      'address',
      'blockquote',
      'dd',
      'dt',
      'figcaption',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'li',
      'p',
      'pre',
      'td',
      'th'
    ].indexOf(tag) >= 0 || hasOwnMeaningfulText(node);
  }

  function mediaTextContextRoot(node, stopRoot) {
    var current = node;
    var candidate = node;
    while (current && current.parentNode) {
      var parent = current.parentNode;
      if (parent === stopRoot) {
        if (
          candidate === node &&
          parent.nodeType === ELEMENT_NODE &&
          !mediaTags.has(tagName(parent)) &&
          isTextMediaContextRoot(parent)
        ) {
          candidate = parent;
        }
        break;
      }
      if (parent.nodeType === ELEMENT_NODE && !mediaTags.has(tagName(parent))) {
        candidate = parent;
      }
      current = parent;
    }
    return candidate || node;
  }

  function declaredImageDimension(node, name) {
    var value = node && node.getAttribute ? node.getAttribute(name) : null;
    // 只认纯数字（像素）写法；`width="100%"` 这类相对值说明不了图有多大。
    var text = String(value === null ? '' : value).trim();
    var pixels = Number(text);
    return text && Number.isFinite(pixels) && pixels > 0 ? pixels : 0;
  }

  // 还没加载完的图（complete === false）拿不到 naturalWidth：先按 width / height 属性
  // 归类，首屏不必等它；加载完后由 VN 的 watchLateImages 复核，归类变了就整章重切。
  // 已经加载完（含加载失败）的图只认真实尺寸，与原判据逐字一致。
  function isLargeImage(node) {
    if (Number(node && node.naturalWidth || 0) > 256 || Number(node && node.naturalHeight || 0) > 256) return true;
    if (!node || node.complete !== false) return false;
    return declaredImageDimension(node, 'width') > 256 || declaredImageDimension(node, 'height') > 256;
  }

  function isInlineGlyphImage(node) {
    return hasClass(node, 'gaiji') || hasClass(node, 'gaiji-line');
  }

  // 书本样式把它排成块级的图（[markBookBlockImages] 在源树还挂在文档上时记下）。
  var BOOK_BLOCK_IMAGE_ATTR = 'data-fushi-vn-book-block';

  // 阅读器自己注入的样式表（与无缝章节脚本 isReaderOwnedStyle 同一判据）：阅读器样式、
  // 首帧遮罩、有声书高亮样式。量「书本样式说它是不是块级」时要先把它们关掉——阅读器的
  // `p > img:only-child { display:block }` 是为纯图段居中写的，不代表书本的意图。
  function isReaderOwnedStyleElement(el) {
    var id = (el && el.id) || '';
    return id === 'fushi-cloak' || id === 'fushi-reader-style' || id.indexOf('__fushi') === 0;
  }

  function isBlockLevelDisplay(display) {
    return display === 'block' || display === 'flex' || display === 'grid' ||
      display === 'table' || display === 'list-item' || display === 'flow-root';
  }

  // 拍板台 design-nmv-fyi-tail ①：书本 CSS 把文字中间的小图排成 `display:block`（行内
  // style 或书本样式表），VN 就把它当独立插图、单独一屏。只能在 detachChapterSource 之前
  // 量：源树一摘下文档，Blink / WebKit 对它 getComputedStyle 一律给空值（BUG-5003）。量的
  // 结果写成节点属性，随节点搬进源树、随 cloneNode 带进屏，之后的归类（切屏、内容流、
  // 迟到图片复核）只读属性、不读样式，挂着与摘下归类一致。
  function markBookBlockImages(doc) {
    var body = doc && doc.body;
    if (!body || typeof getComputedStyle !== 'function') return;
    var images = body.querySelectorAll('img');
    if (!images.length) return;
    var disabled = [];
    var styles = doc.querySelectorAll('style, link[rel~="stylesheet"]');
    for (var i = 0; i < styles.length; i++) {
      var sheet = styles[i].sheet;
      if (!sheet || sheet.disabled || !isReaderOwnedStyleElement(styles[i])) continue;
      sheet.disabled = true;
      disabled.push(sheet);
    }
    try {
      for (var j = 0; j < images.length; j++) {
        var image = images[j];
        if (isInlineGlyphImage(image)) continue;
        if (isBlockLevelDisplay(getComputedStyle(image).display)) {
          image.setAttribute(BOOK_BLOCK_IMAGE_ATTR, '');
        }
      }
    } finally {
      for (var k = 0; k < disabled.length; k++) disabled[k].disabled = false;
    }
  }

  // 只看节点自身携带的信号（文字上下文、真实 / 声明尺寸、block-img 类、挂载时记下的书本
  // 块级标记），不读样式。BUG-5003：VN 归类的对象是 detachChapterSource 搬出来、不挂在
  // 文档上的源树，对它 getComputedStyle 恒为空；归类不能随挂载状态变。
  function isStandaloneImageNode(node, contextRoot) {
    if (isInlineGlyphImage(node)) return false;
    var textContext = mediaTextContextRoot(node, contextRoot);
    if (!hasMeaningfulText(textContext)) return true;
    if (isLargeImage(node)) return true;
    if (hasClass(node, 'block-img')) return true;
    return !!(node && node.hasAttribute && node.hasAttribute(BOOK_BLOCK_IMAGE_ATTR));
  }

  function isStandaloneMediaNode(node, contextRoot) {
    var tag = tagName(node);
    if (tag === 'img') return isStandaloneImageNode(node, contextRoot || node);
    return mediaTags.has(tag);
  }

  // 不进 VN 文本的节点：「哪些文本算正文」的唯一判据 selection.js 的 isNonBodyText（ruby 注释与
  // script / style），VN 不另列标签——另列一份就是与映射表、分页 / 连续不同的第二套口径。
  function isIgnoredNode(node) {
    return !!node && global.fushiSelection.isNonBodyText(node);
  }

  function isContainerNode(node) {
    return !!(node && (node.nodeType === ELEMENT_NODE || node.nodeType === DOCUMENT_FRAGMENT_NODE));
  }

  function topLevelNodeFor(root, node) {
    var current = node;
    while (current && current.parentNode && current.parentNode !== root) {
      current = current.parentNode;
    }
    return current;
  }

  function nearestMediaRenderRoot(root, node) {
    var current = node;
    var candidate = node;
    while (current && current.parentNode && current.parentNode !== root) {
      var parent = current.parentNode;
      if (parent.nodeType === ELEMENT_NODE && !mediaTags.has(tagName(parent))) {
        if (hasMeaningfulTextOutsideChild(parent, current)) break;
        candidate = parent;
      }
      current = parent;
    }
    return candidate || node;
  }

  function ReaderVnContentStream(root, options) {
    this.root = root;
    this.options = options || {};
    this.textEntries = [];
    this.totalStudyChars = 0;
    this.totalRawChars = 0;
    this.totalMatchable = 0;
    this.sourceTextOffsets = new WeakMap();
    this.sourceTextRawOffsets = new WeakMap();
    this.sourceNodeStats = new WeakMap();
    this.sourceOrderIndexes = new WeakMap();
    this.sourcePreorderIndexes = new WeakMap();
    this.mediaNodeEntries = [];
    this.rebuild();
  }

  ReaderVnContentStream.prototype = {
    normalizeText: normalizeText,
    isMatchableChar: isMatchableChar,
    countChars: countChars,
    countRawChars: countRawChars,

    rebuild: function() {
      this.textEntries = [];
      this.sourceTextOffsets = new WeakMap();
      this.sourceTextRawOffsets = new WeakMap();
      this.sourceNodeStats = new WeakMap();
      this.sourceOrderIndexes = new WeakMap();
      this.sourcePreorderIndexes = new WeakMap();
      this.mediaNodeEntries = [];
      this.indexSourcePreorder();

      var topLevelNodes = childrenOf(this.root);
      for (var order = 0; order < topLevelNodes.length; order++) {
        this.sourceOrderIndexes.set(topLevelNodes[order], order);
      }

      var count = 0;
      var rawCount = 0;
      var matchableCount = 0;
      this.walkTextNodes(this.root, (function(node) {
        this.sourceTextOffsets.set(node, count);
        this.sourceTextRawOffsets.set(node, rawCount);
        // 遍历是 VN 自己的（要单独对账），逐节点计数与装章对账共用（R.measureTextNode）。
        var measured = R.measureTextNode(node);
        var entry = {
          node: node,
          order: this.sourceOrderForTextNode(node),
          preorder: this.sourcePreorderForNode(node),
          rubyRoot: this.rubyRootForTextNode(node),
          startChar: count,
          startRaw: rawCount,
          startMatchable: matchableCount,
          text: measured.text
        };
        count += measured.studyUnits;
        rawCount += countRawChars(entry.text);
        matchableCount += measured.matchableLength;
        entry.endChar = count;
        entry.endRaw = rawCount;
        this.textEntries.push(entry);
        this.updateSourceNodeStats(node, entry);
      }).bind(this));

      this.totalStudyChars = count;
      this.totalRawChars = rawCount;
      this.totalMatchable = matchableCount;
      this.mediaNodeEntries = this.collectMediaNodeEntries();
    },

    // Audio uses normalized UTF-16 offsets in the complete source chapter.
    // Raw clone/screen offsets count code points, while startChar counts study
    // units; neither can be passed directly to the audiobook cue index.
    matchableOffsetForRawOffset: function(rawOffset) {
      var target = Number(rawOffset);
      var entries = this.textEntries;
      if (!Number.isFinite(target) || target < 0 || !entries.length) return null;
      var low = 0;
      var high = entries.length - 1;
      while (low < high) {
        var mid = Math.ceil((low + high) / 2);
        if (entries[mid].startRaw <= target) low = mid;
        else high = mid - 1;
      }
      var entry = entries[low];
      var remaining = Math.max(0, target - entry.startRaw);
      var end = 0;
      while (remaining > 0 && end < entry.text.length) {
        end += String.fromCodePoint(entry.text.codePointAt(end)).length;
        remaining--;
      }
      return entry.startMatchable + normalizeText(entry.text.slice(0, end)).length;
    },

    // BUG-3630：章内 raw 偏移（码点计数，与 sourceTextRawOffsets 同一坐标）→ 源章节里的
    // （文本节点, UTF-16 偏移）。屏是源章节的切片克隆，一句话可能被切屏切成两半；取句要回到
    // 源章节才能拿到整句。落在两个节点交界时取「从这里开始的那个字」所在节点（下一节点的 0），
    // 空节点跳过；超出末尾时落到最后一个节点的末尾。
    sourcePositionForRawOffset: function(rawOffset) {
      var target = Number(rawOffset);
      var entries = this.textEntries;
      if (!Number.isFinite(target) || target < 0 || !entries.length) return null;
      var low = 0;
      var high = entries.length - 1;
      while (low < high) {
        var mid = Math.ceil((low + high) / 2);
        if (entries[mid].startRaw <= target) low = mid;
        else high = mid - 1;
      }
      while (low > 0 && entries[low].startRaw === entries[low].endRaw &&
          entries[low - 1].endRaw >= target) {
        low--;
      }
      var entry = entries[low];
      var remaining = Math.max(0, Math.min(target, entry.endRaw) - entry.startRaw);
      var end = 0;
      while (remaining > 0 && end < entry.text.length) {
        end += String.fromCodePoint(entry.text.codePointAt(end)).length;
        remaining--;
      }
      return { node: entry.node, offset: end };
    },

    indexSourcePreorder: function() {
      var index = 0;
      var visit = (function(node) {
        if (!node) return;
        this.sourcePreorderIndexes.set(node, index);
        index += 1;
        childrenOf(node).forEach(visit);
      }).bind(this);
      visit(this.root);
    },

    walkTextNodes: function(root, visit) {
      if (!root || isIgnoredNode(root)) return;
      if (root.nodeType === TEXT_NODE) {
        visit(root);
        return;
      }
      if (!isContainerNode(root)) return;
      var children = childrenOf(root);
      for (var i = 0; i < children.length; i++) {
        this.walkTextNodes(children[i], visit);
      }
    },

    updateSourceNodeStats: function(node, entry) {
      var current = node;
      while (current) {
        var stats = this.sourceNodeStats.get(current);
        if (!stats) {
          this.sourceNodeStats.set(current, {
            hasText: true,
            startChar: entry.startChar,
            endChar: entry.endChar,
            startRaw: entry.startRaw,
            endRaw: entry.endRaw
          });
        } else {
          stats.startChar = Math.min(stats.startChar, entry.startChar);
          stats.endChar = Math.max(stats.endChar, entry.endChar);
          stats.startRaw = Math.min(stats.startRaw, entry.startRaw);
          stats.endRaw = Math.max(stats.endRaw, entry.endRaw);
        }
        if (current === this.root) break;
        current = current.parentNode;
      }
    },

    statsForNode: function(node) {
      return this.sourceNodeStats.get(node) || { hasText: false, startChar: 0, endChar: 0, startRaw: 0, endRaw: 0 };
    },

    sourceOrderForTextNode: function(node) {
      var root = topLevelNodeFor(this.root, node);
      var order = this.sourceOrderIndexes.get(root);
      return order === undefined ? 0 : order;
    },

    idsForNode: function(root, extraIds) {
      var ids = new Set(extraIds || []);
      var visit = function(node) {
        mergeIds(ids, ownIdsForNode(node));
        childrenOf(node).forEach(visit);
      };
      visit(root);
      return ids;
    },

    idsForMediaUnit: function(renderRoot, mediaNode) {
      if (renderRoot === mediaNode) return this.idsForNode(renderRoot);
      var ids = this.idsForNode(mediaNode);
      var current = mediaNode ? mediaNode.parentNode : null;
      while (current) {
        mergeIds(ids, ownIdsForNode(current));
        if (current === renderRoot || current === this.root) break;
        current = current.parentNode;
      }
      return ids;
    },

    textItems: function() {
      var items = [];
      for (var e = 0; e < this.textEntries.length; e++) {
        var entry = this.textEntries[e];
        var text = entry.text;
        var offset = 0;
        var rawOffset = 0;
        var matchableOffset = 0;
        while (offset < text.length) {
          var char = String.fromCodePoint(text.codePointAt(offset));
          var next = offset + char.length;
          // chapterCharStart/End 是**进度偏移**坐标（entry.startChar 同源），所以
          // 用学习单位判据；有声书 cue 的 collectMatchableSegments 仍走 isMatchableChar。
          var matchable = window.fushiStudyUnits.isUnitEnd(text, offset);
          items.push({
            node: entry.node,
            order: entry.order,
            preorder: entry.preorder,
            rubyRoot: entry.rubyRoot,
            char: char,
            start: offset,
            end: next,
            chapterRawStart: entry.startRaw + rawOffset,
            chapterRawEnd: entry.startRaw + rawOffset + 1,
            chapterCharStart: entry.startChar + matchableOffset,
            chapterCharEnd: entry.startChar + matchableOffset + (matchable ? 1 : 0)
          });
          if (matchable) matchableOffset += 1;
          rawOffset += 1;
          offset = next;
        }
      }
      return items;
    },

    containsStandaloneMedia: function(root) {
      return this.containsStandaloneMediaInContext(root, root);
    },

    containsStandaloneMediaInContext: function(root, contextRoot) {
      if (!root || isIgnoredNode(root)) return false;
      if (root.nodeType === ELEMENT_NODE && isStandaloneMediaNode(root, contextRoot || root)) return true;
      return childrenOf(root).some((function(child) {
        return this.containsStandaloneMediaInContext(child, contextRoot || root);
      }).bind(this));
    },

    isInlineMediaNode: function(node, contextRoot) {
      return !!(
        node &&
        node.nodeType === ELEMENT_NODE &&
        mediaTags.has(tagName(node)) &&
        !isStandaloneMediaNode(node, contextRoot || this.root)
      );
    },

    collectMediaNodeEntries: function() {
      var result = [];
      var visit = (function(node) {
        if (!node || isIgnoredNode(node)) return;
        if (node.nodeType === ELEMENT_NODE && mediaTags.has(tagName(node))) {
          result.push({
            node: node,
            preorder: this.sourcePreorderForNode(node)
          });
          return;
        }
        childrenOf(node).forEach(visit);
      }).bind(this);
      visit(this.root);
      result.sort(function(a, b) {
        return a.preorder - b.preorder;
      });
      return result;
    },

    mediaNodes: function() {
      return this.mediaNodeEntries || [];
    },

    hasVisibleTextBetweenPreorder: function(_root, start, end) {
      if (end <= start) return false;
      for (var i = 0; i < this.textEntries.length; i++) {
        var entry = this.textEntries[i];
        if (entry.preorder <= start) continue;
        if (entry.preorder >= end) break;
        if (String(entry.text || '').trim()) return true;
      }
      return false;
    },

    mediaUnits: function() {
      var result = [];
      var visit = (function(node) {
        if (!node || isIgnoredNode(node)) return;
        if (node.nodeType === ELEMENT_NODE && isStandaloneMediaNode(node, this.root)) {
          var renderRoot = this.renderRootForMediaNode(node);
          var position = this.sourcePositionForNode(renderRoot);
          result.push({
            node: renderRoot,
            mediaNode: node,
            renderRoot: renderRoot,
            tagName: tagName(node),
            mediaTagName: tagName(node),
            renderRootTagName: tagName(renderRoot),
            sourceOrder: this.sourceOrderForNode(renderRoot),
            preorder: this.sourcePreorderForNode(node),
            startChar: position.startChar,
            endChar: position.endChar,
            startRaw: position.startRaw,
            endRaw: position.endRaw,
            ids: this.idsForMediaUnit(renderRoot, node)
          });
          return;
        }
        childrenOf(node).forEach(visit);
      }).bind(this);
      visit(this.root);
      result.sort(function(a, b) {
        return a.preorder - b.preorder;
      });
      return result;
    },

    renderRootForMediaNode: function(node) {
      return nearestMediaRenderRoot(this.root, node);
    },

    sourceOrderForNode: function(node) {
      var root = topLevelNodeFor(this.root, node);
      var order = this.sourceOrderIndexes.get(root);
      return order === undefined ? 0 : order;
    },

    sourcePreorderForNode: function(node) {
      var order = this.sourcePreorderIndexes.get(node);
      return order === undefined ? 0 : order;
    },

    sourcePositionForNode: function(node) {
      var stats = this.statsForNode(node);
      if (stats.hasText) return stats;
      var preorder = this.sourcePreorderForNode(node);
      var previous = null;
      for (var i = 0; i < this.textEntries.length; i++) {
        var entry = this.textEntries[i];
        if (entry.preorder > preorder) {
          return {
            hasText: false,
            startChar: entry.startChar,
            endChar: entry.startChar,
            startRaw: entry.startRaw,
            endRaw: entry.startRaw
          };
        }
        if (entry.preorder < preorder) previous = entry;
      }
      var char = previous ? previous.endChar : 0;
      var raw = previous ? previous.endRaw : 0;
      return { hasText: false, startChar: char, endChar: char, startRaw: raw, endRaw: raw };
    },

    // ruby 的判据只在 selection.js 写一次（rubyForNode），这里只给出 VN 根作上界。
    rubyRootForTextNode: function(node) {
      return global.fushiSelection.rubyForNode(node, this.root);
    }
  };

  global.fushiReaderVnContentStream = {
    create: function(root, options) {
      return new ReaderVnContentStream(root, options);
    },
    isLargeImage: isLargeImage,
    isStandaloneImage: isStandaloneImageNode,
    markBookBlockImages: markBookBlockImages
  };
})(window);
(function(global) {
  'use strict';

  function ReaderVnRangeMap(reader) {
    this.reader = reader;
    this.cloneTextOffsets = new WeakMap();
    this.cloneTextRawOffsets = new WeakMap();
  }

  ReaderVnRangeMap.prototype = {
    registerCloneTextOffset: function(node, charOffset, rawOffset) {
      this.cloneTextOffsets.set(node, charOffset === undefined ? 0 : charOffset);
      this.cloneTextRawOffsets.set(node, rawOffset === undefined ? 0 : rawOffset);
    },

    cloneTextOffsetForNode: function(node) {
      return this.cloneTextOffsets.get(node);
    },

    cloneTextRawOffsetForNode: function(node) {
      return this.cloneTextRawOffsets.get(node);
    },

    collectRawSegments: function(offset, length) {
      var start = Number(offset) || 0;
      var end = start + Math.max(0, Number(length) || 0);
      var segments = [];
      var walker = this.reader.createWalker();
      var node;
      while (node = walker.nextNode()) {
        var nodeStart = this.reader.nodeStartRawOffsets.get(node);
        if (nodeStart === undefined) continue;
        var text = node.textContent || '';
        var rawCursor = nodeStart;
        var i = 0;
        var segment = null;
        var flushSegment = function() {
          if (!segment) return;
          segments.push(segment);
          segment = null;
        };
        while (i < text.length && rawCursor < end) {
          var char = String.fromCodePoint(text.codePointAt(i));
          var next = i + char.length;
          if (rawCursor >= start) {
            if (!segment) {
              segment = { node: node, start: i, end: next };
            } else {
              segment.end = next;
            }
          }
          rawCursor += 1;
          i = next;
        }
        flushSegment();
      }
      return segments;
    },

    collectMatchableCueRanges: function(cues) {
      var result = [];
      for (var i = 0; i < cues.length; i++) {
        var cue = cues[i];
        if (!cue || !cue.id) continue;
        var start = Math.max(0, Number(cue.start) || 0);
        var length = Math.max(0, Number(cue.length) || 0);
        // BUG-2907：与翻页 / 滚动同一份标点归属，句末「。」、句首「「」进当前句。
        result.push({
          id: cue.id,
          ranges: window.fushiSentenceAudioOwnership.extendSegments(
            this.collectMatchableSegments(start, start + length),
            this.reader.isMatchableChar.bind(this.reader)
          )
        });
      }
      return result;
    },

    collectMatchableSegments: function(startOffset, endOffset) {
      var start = Math.max(0, Number(startOffset) || 0);
      var end = Math.max(start, Number(endOffset) || 0);
      var ranges = [];
      if (end <= start) return ranges;
      var walker = this.reader.createWalker();
      var node;
      while (node = walker.nextNode()) {
        var nodeStart = this.reader.getMatchableOffset(node, 0);
        if (nodeStart === null) continue;
        var text = node.textContent || '';
        var cursor = nodeStart;
        var offset = 0;
        var segment = null;
        var flushSegment = function() {
          if (!segment) return;
          ranges.push(segment);
          segment = null;
        };
        while (offset < text.length && cursor < end) {
          var char = String.fromCodePoint(text.codePointAt(offset));
          var next = offset + char.length;
          if (this.reader.isMatchableChar(char)) {
            if (cursor >= start && cursor < end) {
              if (!segment) {
                segment = { node: node, start: offset, end: next };
              } else {
                segment.end = next;
              }
            } else {
              flushSegment();
            }
            cursor += char.length;
            if (cursor === end) flushSegment();
          } else if (segment) {
            segment.end = next;
          } else if (cursor > start && cursor < end) {
            segment = { node: node, start: offset, end: next };
          }
          offset = next;
        }
        flushSegment();
      }
      return ranges;
    }
  };

  global.fushiReaderVnRangeMap = {
    create: function(reader) {
      return new ReaderVnRangeMap(reader);
    }
  };
})(window);

// 不分页、不原生滚动的明确语义放在最前面（优先级最低）：VN 对象与下面的契约实现同名
// 时以后者为准。
var vnClickAdvance = !!C.vnClickAdvance;
window.fushiReader = Object.assign({}, R.unpagedSemantics(), R.nonScrollingSemantics(), {
  revealSpeed: C.vnRevealSpeed,
  screenMode: C.vnScreenMode,
  sentencesPerScreen: C.vnSentencesPerScreen,
  preserveDialogue: C.vnPreserveDialogue,
  mergeCrossScreenSentenceAudioCues: C.vnMergeCrossScreenSentenceAudioCues,
  initialSentenceAudioCues: C.sentenceAudioCues,
  initialProgress: C.initialProgress,
  initialFragment: C.initialFragment,
  initialHighlights: [],
  nativeSelectionActive: false,
  activeCueId: null,
  activeSelectorCue: null,
  sentenceAudioCues: [],
  sentenceAudioCueMap: new Map(),
  // cue id → 在源章节里按原文重定位后的 {start, len}（见 resolveSentenceAudioCueSpans）。
  sentenceAudioCueSpans: new Map(),
  sentenceAudioCuesSignature: null,
  cueWrappers: new Map(),
  // BUG-3518 / BUG-3741：支持 CSS Highlight 的引擎上当前屏的句子不包裹，登记成 live Range
  // （见选区脚本 window.__fushiCueRanges.availableForLiveText）。
  cueRanges: new Map(),
}, R.restoreProtocol(C), P.rubyGap(C), {
  cueSourceRanges: new Map(),
  nodeStartOffsets: new WeakMap(),
  nodeStartRawOffsets: new WeakMap(),
  contentStream: null,
  rangeMap: null,
  sentenceDelimiters: '。！？.!?।॥',
  totalChapterChars: 0,
  currentScreenIndex: 0,
  revealComplete: true,
  revealTimer: null,
  revealSegments: [],
  revealCursor: 0,
  readyPromise: null,

  isVertical: function() {
    var targets = [
      this.screen,
      document.querySelector('.fushi-vn-content'),
      this.stage,
      document.body,
      document.documentElement
    ];
    for (var i = 0; i < targets.length; i++) {
      var target = targets[i];
      if (!target) continue;
      var writingMode = window.getComputedStyle(target).writingMode || '';
      if (writingMode.indexOf('vertical') === 0) return true;
    }
    return this.readerCssVariable('--fushi-reader-vertical-writing') === '1';
  },
  readerCssVariable: function(name) {
    return window.getComputedStyle(document.documentElement).getPropertyValue(name).trim();
  },
  isFurigana: function(node) {
    return R.textSemantics.isFurigana(node);
  },
  // 非正文（ruby 注释与 script / style）：判据只在 selection.js 的 isNonBodyText。
  isIgnoredElement: function(node) {
    return !!node && R.textSemantics.isNonBodyText(node);
  },
  // 不搬进显示副本的元素：不渲染的 script / style（ruby 注释要照常显示，不在此列）。
  isDiscardedCloneElement: function(node) {
    return !!node && window.fushiSelection.isUnrendered(node);
  },
  isUnrevealed: function(node) {
    var el = node && node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    return !!(el && el.closest('[data-fushi-visual-novel-unrevealed]'));
  },
  textSemantics: function() {
    return R.textSemantics;
  },
  normalizeText: function(text) {
    return this.textSemantics().normalizeText(text);
  },
  countChars: function(text) {
    return this.textSemantics().countChars(text);
  },
  countRawChars: function(text) {
    return this.textSemantics().countRawChars(text);
  },
  isMatchableChar: function(char) {
    return this.textSemantics().isMatchableChar(char);
  },
  createWalker: function(rootNode) {
    var root = rootNode || this.screen || document.body;
    return document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => {
        if (R.textSemantics.isNonBodyText(n) || this.isUnrevealed(n)) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      }
    });
  },
  getRect: function(target) {
    var rect = target.getClientRects()[0];
    return rect || target.getBoundingClientRect();
  },
  // 初次恢复回执（notifyRestoreComplete / notifyRestoreFailed）用 core 的共用实现：
  // 与分页 / 连续同一份契约——每个文档的初次恢复只有一个结局，已发过回执就不再补发
  // 失败回执（gap-readerjs1-2）。hoshi 原版经原生 @JavascriptInterface
  // (FushiReaderRestore) 回报，Fushi 是 InAppWebView，走同一个 'onRestoreComplete'。
  buildNodeOffsets: function() {
    var offsets = new WeakMap();
    var rawOffsets = new WeakMap();
    var walker = this.createWalker();
    var currentScreen = this.screens && this.screens[this.currentScreenIndex];
    var fallbackCount = currentScreen ? this.screenStartCharCount(currentScreen) : 0;
    var fallbackRawCount = currentScreen ? this.screenStartRawCount(currentScreen) : 0;
    var node;
    while (node = walker.nextNode()) {
      var mappedCount = this.rangeMap.cloneTextOffsetForNode(node);
      var mappedRawCount = this.rangeMap.cloneTextRawOffsetForNode(node);
      var startCount = mappedCount !== undefined ? mappedCount : fallbackCount;
      var startRawCount = mappedRawCount !== undefined ? mappedRawCount : fallbackRawCount;
      offsets.set(node, startCount);
      rawOffsets.set(node, startRawCount);
      fallbackCount = startCount + this.countChars(node.textContent);
      fallbackRawCount = startRawCount + this.countRawChars(node.textContent);
    }
    this.nodeStartOffsets = offsets;
    this.nodeStartRawOffsets = rawOffsets;
  },
  getMatchableOffset: function(node, offset) {
    var rawStart = this.nodeStartRawOffsets.get(node);
    // BUG-3630：取句回到源章节（见 sourceTextPosition），句首 / 句尾节点是源节点而不是
    // 当前屏的克隆，按源节点自己的章内 raw 偏移换算。
    if (rawStart === undefined) rawStart = this.sourceTextRawOffsetForNode(node);
    if (rawStart === undefined || !this.contentStream) return null;
    var prefix = (node.textContent || '').slice(0, offset);
    return this.contentStream.matchableOffsetForRawOffset(
      rawStart + this.countRawChars(prefix));
  },
  // BUG-3630：当前屏克隆里的（文本节点, 偏移）→ 源章节里的同一位置。VN 只把一屏的切片
  // 克隆进 document，切屏可以落在一句话中间（量尺装不下时按字切，ruby 是原子单元），
  // 在克隆上取句会被屏首 / 屏尾截断——用户报「書|きと同じ…」制卡只拿到半句。选区脚本的
  // getSentenceContext 先经这里回到源章节再按标点取句，句子边界与分页 / 连续模式一致。
  // 不是当前屏克隆的节点（源节点本身、未登记偏移的节点）返回 null，调用方原地取句。
  sourceTextPosition: function(node, offset) {
    if (!node || !this.contentStream ||
        typeof this.contentStream.sourcePositionForRawOffset !== 'function') return null;
    var rawStart = this.nodeStartRawOffsets.get(node);
    if (rawStart === undefined) return null;
    var prefix = (node.textContent || '').slice(0, offset);
    return this.contentStream.sourcePositionForRawOffset(
      rawStart + this.countRawChars(prefix));
  },
  // 首屏不等图片（与分页 / 连续 shell 的 TODO-1074 同一取舍）。此前 initialize 要等源章节
  // 每一张 <img> 的 load / error 才切屏，没有任何时限：一张迟迟不结束的图就让首屏一直
  // 不出，body 已被搬空，宿主 8 秒兜底揭开遮罩后看到的是空白。
  //
  // 图片尺寸在 VN 里有两处用途，都改成「先按已知信息切，图到了再复核」：
  // - 归类（独立图片屏 vs 行内）：内容流的 isLargeImage 对没加载完的图先认 width / height
  //   属性；图 load / error 后复核，归类变了就整章重建屏表（局部重算不可行：屏表按整章
  //   顺序切，一张图从行内变成独立屏会改变其后所有屏的下标）。
  // - 拆屏量尺：行内图的真实尺寸会改变所在文字屏装得下多少，归类没变也要按新尺寸重切。
  // 两种都经 refitScreensToCurrentViewport：当前屏的内容没变就原地不动（不清选区、不打断
  // 逐字显现），变了才按当前屏首字符偏移落回。同一批迟到的图合并成一次重切。
  //
  // 两种都不沾的图不重切：归类没变、且在所属块里本来就是独立媒体的图（纯图片段的插图、
  // 属性已写明大尺寸的图）所在的屏不可拆、不参与量屏，它的尺寸改变不了任何一屏。多插图章
  // 的图解码时间错开，每张都整章重量一遍会在首屏逐字显现时连续占住主线程。
  //
  // 归类按切屏实际用到的两个上下文各记一份：所属块（buildBlockScreens /
  // buildSentenceAtomicRoots 的 containsStandaloneMedia(块)）与整章根（内容流 mediaUnits）。
  watchLateImages: function() {
    var api = window.fushiReaderVnContentStream;
    if (!api || typeof api.isStandaloneImage !== 'function') return;
    var images = this.sourceRoot && this.sourceRoot.querySelectorAll
      ? Array.from(this.sourceRoot.querySelectorAll('img'))
      : [];
    var pending = images.filter(function(img) { return !img.complete; });
    if (!pending.length) return;
    var sources = this.collectBlockScreenSources(this.sourceRoot);
    var chapterRoot = this.sourceRoot;
    var self = this;
    pending.forEach(function(img) {
      var block = self.blockScreenSourceOf(sources, img);
      var classify = function() {
        return {
          // 没找到所属块（不会进任何屏）时按行内处理：宁可多切一次。
          inBlock: !!block && api.isStandaloneImage(img, block),
          inChapter: api.isStandaloneImage(img, chapterRoot)
        };
      };
      var before = classify();
      var settle = function() {
        img.removeEventListener('load', settle);
        img.removeEventListener('error', settle);
        var after = classify();
        var reclassified = after.inBlock !== before.inBlock ||
          after.inChapter !== before.inChapter;
        if (!reclassified && after.inBlock) return;
        self.scheduleLateImageRelayout(reclassified);
      };
      img.addEventListener('load', settle);
      img.addEventListener('error', settle);
    });
  },
  blockScreenSourceOf: function(sources, node) {
    for (var i = 0; i < sources.length; i++) {
      var source = sources[i].node;
      if (source === node || (source.contains && source.contains(node))) return source;
    }
    return null;
  },
  scheduleLateImageRelayout: function(reclassified) {
    if (reclassified) this.lateImageReclassified = true;
    if (this.lateImageRelayoutScheduled) return;
    this.lateImageRelayoutScheduled = true;
    // 合并同一批 load 事件（零延时任务只为排到已入队的 load 事件之后，不是等待）。
    setTimeout(() => {
      this.lateImageRelayoutScheduled = false;
      var rebuild = this.lateImageReclassified === true;
      this.lateImageReclassified = false;
      this.refitScreensToCurrentViewport(undefined, rebuild);
    }, 0);
  },
  initialize: function() {
    if (this.readyPromise) return this.readyPromise;
    this.readyPromise = Promise.resolve(document.fonts && document.fonts.ready)
      .then(() => {
        // BUG-1688：视口 meta 必须最先落地。缺了它 WKWebView 按 980 CSS px 布局再
        // 缩放，文档的 CSS 像素空间与 Dart 逻辑像素空间差 ~2.6 倍（iOS 实测
        // innerWidth=980 vs dartPageWidth=375），下面写进去的 px 全是错单位。
        this.applyViewportMeta();
        // 几何变量必须在建舞台/量屏之前落地——`fitScreensToViewport` 是按当前
        // `.fushi-vn-screen` 盒切屏的，晚一步就会先按错的盒切一遍。
        this.applyViewportVars();
        // 整章正文此刻还挂在文档里、加载时已经排好版：摘下之前把各块的尺寸记下来。
        this.measureSourceExtents();
        this.detachChapterSource();
        this.ensureStage();
        this.applyImageMaxVars();
        this.buildSourceIndexes();
        this.setSentenceAudioCueData(this.initialSentenceAudioCues);
        // 与 buildScreens 同一个同步块：登记时记下的归类就是这次切屏用的归类。
        this.watchLateImages();
        this.buildScreens();
        this.renderInitialScreen();
        window.addEventListener('resize', () => this._onNativeViewportResized());
        this.notifyRestoreComplete();
      })
      .catch((error) => {
        // TODO-1085 (BUG-513): notifyRestoreComplete is the ONLY signal that
        // clears the Dart-side loading mask (reader_fushi_page.dart's
        // `if (!_readerContentReady) Positioned.fill(ColoredBox)`). It is the
        // last statement of the happy path AND every restore method awaits this
        // same readyPromise, so a reject anywhere in the chain (buildSourceIndexes
        // / buildScreens / renderInitialScreen throwing on odd chapter markup)
        // silently swallows the notify -> the mask hangs until the 8s content
        // -ready timeout fallback. Fail-open: still fire notifyRestoreComplete so
        // the mask is released (degrades to empty/partial screen, never a
        // permanent black cover).
        try {
          if (window.console && console.error) {
            console.error('[FushiVN] initialize failed', error);
          }
        } catch (_ignored) {}
        this.notifyRestoreComplete();
      });
    return this.readyPromise;
  },
  ensureReady: function() {
    return this.readyPromise || this.initialize();
  },
  detachChapterSource: function() {
    if (this.sourceRoot) return;
    // 摘下之前记下书本样式排成块级的图：摘下后再也量不到（拍板台 design-nmv-fyi-tail ①）。
    var contentStreamApi = window.fushiReaderVnContentStream;
    if (contentStreamApi && typeof contentStreamApi.markBookBlockImages === 'function') {
      contentStreamApi.markBookBlockImages(document);
    }
    this.sourceRoot = document.createElement('div');
    var children = Array.from(document.body.childNodes);
    for (var i = 0; i < children.length; i++) {
      this.sourceRoot.appendChild(children[i]);
    }
    if (document.body.replaceChildren) {
      document.body.replaceChildren();
    } else {
      while (document.body.firstChild) document.body.removeChild(document.body.firstChild);
    }
  },
  // 估「哪些屏一定装得下」用的底料：整章正文在加载时的那次排版里，每个屏源块沿块轴占多长
  // （连到下一块的间距一起算），以及那时的行长与字面积。摘下正文之后再也量不到。
  measureSourceExtents: function() {
    this.sourceFitBasis = null;
    var body = document.body;
    if (!body || !body.getBoundingClientRect || !document.createRange) return;
    var vertical = this.isVertical();
    var contentStreamApi = window.fushiReaderVnContentStream;
    // 块级插图的归类（collectBlockScreenSources 要用）只有挂着的时候量得到；标记幂等。
    if (contentStreamApi && typeof contentStreamApi.markBookBlockImages === 'function') {
      contentStreamApi.markBookBlockImages(document);
    }
    var range = document.createRange();
    var blocks = this.collectBlockScreenSources(body).map(function(source) {
      var target = source.node;
      if (target.nodeType === Node.TEXT_NODE) {
        range.selectNodeContents(target);
        target = range;
      }
      var rect = target.getBoundingClientRect();
      // 图还没解码完的块此刻的尺寸作不了数，按肯定装不下算、留给实测。
      var unloaded = source.node.nodeType !== Node.TEXT_NODE &&
        Array.from(source.node.querySelectorAll('img')).some(function(img) { return !img.complete; });
      return {
        node: source.node,
        start: vertical ? -rect.right : rect.top,
        extent: unloaded ? Infinity : vertical ? rect.width : rect.height,
        evenText: source.node.nodeType === Node.TEXT_NODE ||
          !source.node.querySelector('img, svg, video, table')
      };
    });
    for (var i = 0; i + 1 < blocks.length; i++) {
      blocks[i].extent = Math.max(blocks[i].extent, blocks[i + 1].start - blocks[i].start);
    }
    this.sourceFitBasis = {
      blocks: blocks,
      inlineSize: vertical ? body.clientHeight : body.clientWidth,
      type: this.typeSizeOf(body)
    };
  },
  // 行高，与一个字占的面积（字号 × 行高；只用来比较两套样式之间的倍数）。
  typeSizeOf: function(element) {
    var style = window.getComputedStyle(element);
    var fontSize = parseFloat(style.fontSize) || 0;
    var line = parseFloat(style.lineHeight) || fontSize;
    return { line: line, area: fontSize * line };
  },
  // 返回「这一屏肯定装得下吗」的判断函数；没有底料时返回 null，逐屏实测。
  // 按本屏覆盖的原文区间把各块占的长度加起来，折算到屏盒的行长与当前字面积（只占一块的一部分
  // 时按字数折算；块里有图 / 表格时字数说明不了长度，按整块算），凡是折算过的每块另加一行，
  // 盖住折行取整。合计不超过屏盒的八成五才算肯定装得下：余量留给字宽不匀与屏内外样式的小差别。估算只省掉实测，不作数——
  // 屏真正显示出来时 confirmScreenFits 用实测的判据再核一次，不符就弃用底料、全部实测重切。
  screenFitEstimator: function() {
    var basis = this.sourceFitBasis;
    if (!basis || !basis.blocks.length || !(basis.inlineSize > 0) || !(basis.type.area > 0)) return null;
    var box = this.screenContentBox();
    var vertical = this.isVertical();
    var inlineSize = vertical ? box.height : box.width;
    var blockSize = vertical ? box.width : box.height;
    if (!(inlineSize > 0) || !(blockSize > 0)) return null;
    if (!basis.spans) {
      basis.spans = [];
      for (var i = 0; i < basis.blocks.length; i++) {
        var stats = this.statsForSourceNode(basis.blocks[i].node);
        if (!stats.hasText) continue;
        basis.spans.push({
          startRaw: stats.startRaw,
          endRaw: stats.endRaw,
          extent: basis.blocks[i].extent,
          evenText: basis.blocks[i].evenText
        });
      }
    }
    var spans = basis.spans;
    var type = this.typeSizeOf(this.screen);
    var scale = basis.inlineSize / inlineSize * (type.area / basis.type.area);
    var rewrapped = Math.abs(scale - 1) > 0.001;
    var limit = blockSize * 0.85;
    var self = this;
    return function(screen) {
      var startRaw = self.screenStartRawCount(screen);
      var endRaw = self.screenEndRawCount(screen);
      var low = 0;
      var high = spans.length;
      while (low < high) {
        var mid = (low + high) >> 1;
        if (spans[mid].endRaw <= startRaw) low = mid + 1; else high = mid;
      }
      var total = 0;
      var uncovered = endRaw - startRaw;
      for (var at = low; at < spans.length && spans[at].startRaw < endRaw; at++) {
        var span = spans[at];
        var covered = Math.min(endRaw, span.endRaw) - Math.max(startRaw, span.startRaw);
        var share = covered / (span.endRaw - span.startRaw);
        uncovered -= covered;
        if (!span.evenText) share = 1;
        total += span.extent * share * scale + (share < 1 || rewrapped ? type.line : 0);
        if (total > limit) return false;
      }
      // 不在任何块里的字（块间空白）按字面积摊。
      return total > 0 && total + uncovered * type.area / inlineSize <= limit;
    };
  },
  // 按估算放行的屏（fitAssumed）第一次上屏时核实。返回 false = 估错了：屏表已经全部按实测
  // 重切，调用方按原来的目标重新找屏（旧下标与旧屏的起点都不再等于目标）。
  confirmScreenFits: function(index, content) {
    var screen = this.screens[index];
    if (!screen || !screen.fitAssumed) return true;
    if (this.measuredContentFits({ root: this.screen, content: content })) {
      screen.fitAssumed = false;
      return true;
    }
    this.sourceFitBasis = null;
    this.refitScreens();
    return false;
  },
  applyViewportMeta: function() {
  R.initViewport();

  },
  applyViewportVars: function() {
    // BUG-1688：VN 舞台的可用盒由 `_vnLayoutCss` 写成
    // `padding-top: calc(<margin>vh + var(--chrome-top-inset, 0px))`，量尺
    // `createScreenMeasurement` 又读 `--page-width / --page-height`。这四个变量原先
    // **只有**分页/连续 shell 的 `initialize` 会写（reader_pagination_scripts.dart
    // 的 `--chrome-*-inset` / `--page-*`），VN 从来不写 → 全部落到 0px / 100vw /
    // 100vh 兜底：舞台按整个视口排版、量尺比真实屏大出整条 chrome 预留带，于是每屏
    // 首尾行都被顶栏/底栏盖住（iOS 上还要再叠刘海与 home indicator，所以最严重）。
    // 这里与分页 shell 用同一份 C 字段、同一组变量名对齐，VN 不再自成一套几何。
    window.__fushiReaderGeometry.chromeInsets(
        C.chromeTopInset, C.chromeBottomInset, C.chromeLeftInset, C.chromeRightInset);
    var pageWidth = Number(C.dartPageWidth) || window.innerWidth || 0;
    var pageHeight = Number(C.dartPageHeight) || window.innerHeight || 0;
    window.__fushiReaderGeometry.pageBox(pageWidth, pageHeight, pageHeight);
  },
  ensureStage: function() {
    if (this.stage && this.screen) return;
    this.stage = document.createElement('div');
    this.stage.className = 'fushi-vn-stage';
    this.screen = document.createElement('div');
    this.screen.className = 'fushi-vn-screen';
    this.stage.appendChild(this.screen);
    document.body.appendChild(this.stage);
  },
  applyImageMaxVars: function() {
    // TODO-1085 (BUG-513): the shared reader image CSS
    // (reader_content_styles.dart: `img.block-img`, `img:not(.block-img)`, `svg`)
    // sizes images against `--fushi-image-max-width` / `--fushi-image-max-height`.
    // The paginated/continuous shell sets those vars in initialize/updatePageSize
    // from its content-box; the VN shell never did, so they stayed at the CSS
    // fallbacks (`95vw` / `calc(--page-height - 22px)`). Combined with a
    // never-promoted `<img>` (see setupReaderImages) that collapses inside the
    // shrink-to-fit `.fushi-vn-content` flex item, VN images rendered tiny. Set
    // the vars to the actual VN viewport so a promoted `.block-img` fills the
    // screen the same way it does in paginated mode.
    var ratio = K.imageWidthRatio;
    // BUG-1688：「实际 VN 视口」就是 `.fushi-vn-screen` 这个盒——它已扣掉 chrome
    // 预留带与用户边距。原来读 window.innerWidth/Height（整个视口）会把插图算到
    // 能盖住顶栏/底栏的尺寸。取不到盒时才回退整视口（首屏极早期调用）。
    // BUG-3395：用户左右边距是屏盒的 padding，rect 宽高是 border-box、含 padding。按它
    // 算上限时，边距一加大（右边距 9%）插图就比内容盒宽，只能往一侧溢出被裁（iOS 实机
    // 插图左缘切掉一截、整体偏右）。上限取扣掉 padding 的内容盒。
    var box = this.screenContentBox();
    R.imageBox.set({ w: Math.max(1, Math.floor(box.width * ratio)), h: box.height });
  },
  // 屏盒扣掉 padding 的内容盒；取不到盒时退回整个视口。
  screenContentBox: function() {
    var screenBox = this.screen && this.screen.getBoundingClientRect
      ? this.screen.getBoundingClientRect()
      : null;
    var padX = 0;
    var padY = 0;
    if (screenBox && screenBox.width > 0 && screenBox.height > 0) {
      var screenStyle = window.getComputedStyle(this.screen);
      padX = (parseFloat(screenStyle.paddingLeft) || 0) + (parseFloat(screenStyle.paddingRight) || 0);
      padY = (parseFloat(screenStyle.paddingTop) || 0) + (parseFloat(screenStyle.paddingBottom) || 0);
    }
    return {
      width: Math.max(1, ((screenBox && screenBox.width) || window.innerWidth || 0) - padX),
      height: Math.max(1, ((screenBox && screenBox.height) || window.innerHeight || 0) - padY)
    };
  },
  buildSourceIndexes: function() {
    var contentStreamFactory = window.fushiReaderVnContentStream && window.fushiReaderVnContentStream.create;
    if (!contentStreamFactory) {
      throw new Error('fushiReaderVnContentStream is required for visual novel reader');
    }
    var rangeMapFactory = window.fushiReaderVnRangeMap && window.fushiReaderVnRangeMap.create;
    if (!rangeMapFactory) {
      throw new Error('fushiReaderVnRangeMap is required for visual novel reader');
    }
    this.contentStream = contentStreamFactory(this.sourceRoot);
    this.rangeMap = rangeMapFactory(this);
    this.totalChapterChars = this.contentStream.totalStudyChars;
    // VN 的坐标出自 contentStream 自己的正文遍历（walkTextNodes / isIgnoredNode），不是
    // install 对账过的那条序列：建好就把它的总数接进映射表对账（见 R.reconcileTextMap）。
    R.reconcileTextMap(C, 'vn-source', {
      studyUnits: this.contentStream.totalStudyChars,
      matchableLength: this.contentStream.totalMatchable
    });
  },
  buildScreens: function() {
    var mode = String(this.screenMode || '').toLowerCase();
    var baseScreens;
    if (mode === 'sentence' || mode === 'sentences') {
      baseScreens = this.buildSentenceScreens();
    } else {
      baseScreens = this.buildBlockScreens();
    }
    // BUG-3395：纯图片 screen 保持独立一屏、按整屏上限铺满。BUG-1244 曾把它附到下一
    // 句/下一块同屏渲染，但插图按整屏上限排版，同屏文字被挤出可视区（竖排整段落到屏
    // 左外侧，有声书正读的那句看不见）。「逐句跟随不略过零宽图片屏」改由跟随路径自己
    // 处理：跨过图片屏且开了图片暂停时先停在图上（pauseAtCrossedMediaScreen）。
    this.baseScreens = baseScreens;
    this.screens = this.mergeSentenceAudioCrossScreenScreens(baseScreens);
    if (!this.screens.length) {
      this.screens.push(this.screenDescriptor({
        startCharCount: 0,
        endCharCount: 0,
        startRawCount: 0,
        endRawCount: 0,
        ids: new Set(),
        splittable: false,
        render: () => document.createDocumentFragment()
      }));
    }
    this.screens = this.fitScreensToViewport(this.screens);
    this.assignScreenProgressAnchors();
  },
  screenDescriptor: function(options) {
    var source = options || {};
    var startChar = this.normalizedScreenCount(source.startCharCount, 0);
    var endChar = Math.max(startChar, this.normalizedScreenCount(source.endCharCount, startChar));
    var startRaw = this.normalizedScreenCount(source.startRawCount, 0);
    var endRaw = Math.max(startRaw, this.normalizedScreenCount(source.endRawCount, startRaw));
    var render = typeof source.render === 'function'
      ? source.render
      : function() { return document.createDocumentFragment(); };
    return {
      standalone: !!source.standalone,
      order: source.order,
      preorder: source.preorder,
      startCharCount: startChar,
      endCharCount: endChar,
      startRawCount: startRaw,
      endRawCount: endRaw,
      progressAnchor: Number.isFinite(Number(source.progressAnchor)) ? Number(source.progressAnchor) : null,
      ids: source.ids instanceof Set ? new Set(source.ids) : new Set(source.ids || []),
      splittable: !!source.splittable,
      mediaStop: !!source.mediaStop,
      render: render
    };
  },
  isMediaOnlyScreen: function(screen) {
    return !!(screen && screen.mediaStop) &&
      this.screenStartCharCount(screen) === this.screenEndCharCount(screen);
  },
  // BUG-3395（取代 BUG-1244「把图附到相邻文字同屏」）：纯图片屏没有字符范围，逐句
  // 跟随按 cue 偏移直接跳到下一条文字屏会略过它。跟随向前跨过图片屏（或音频刚从上
  // 一章读进本章、目标屏之前有章首图）且宿主开了图片暂停（pauseEnabled =
  // imagePauseSec > 0，与分页 / 连续模式 TODO-724 同一个门）时，先整屏停在图上并发
  // onImageDetected；Dart 暂停 imagePauseSec 秒，恢复时 snapReaderToAudio 重新跟随
  // 当前 cue，落到句子屏。图片暂停关闭时跳过插图，与另两种 view mode 一致。
  pauseAtCrossedMediaScreen: function(targetIndex, pauseEnabled, fromChapterStart) {
    if (!pauseEnabled || !this.screens || !this.screens.length) return false;
    var from = fromChapterStart ? -1 : this.currentScreenIndex;
    for (var i = from + 1; i < targetIndex; i++) {
      if (!this.isMediaOnlyScreen(this.screens[i])) continue;
      this.renderScreen(i, true);
      window.fushiBridge.emit('onImageDetected');
      return true;
    }
    return false;
  },
  normalizedScreenCount: function(value, fallback) {
    var parsed = Number(value);
    if (!Number.isFinite(parsed)) return fallback;
    return Math.max(0, parsed);
  },
  screenStartCharCount: function(screen) {
    return this.normalizedScreenCount(screen && screen.startCharCount, 0);
  },
  screenEndCharCount: function(screen) {
    return Math.max(this.screenStartCharCount(screen), this.normalizedScreenCount(screen && screen.endCharCount, this.screenStartCharCount(screen)));
  },
  screenStartRawCount: function(screen) {
    return this.normalizedScreenCount(screen && screen.startRawCount, 0);
  },
  screenEndRawCount: function(screen) {
    return Math.max(this.screenStartRawCount(screen), this.normalizedScreenCount(screen && screen.endRawCount, this.screenStartRawCount(screen)));
  },
  screenIds: function(screen) {
    return screen && screen.ids instanceof Set ? screen.ids : new Set();
  },
  screenContainsFragment: function(screen, fragment) {
    return this.screenIds(screen).has(fragment);
  },
  screenContainsCharOffset: function(screen, offset) {
    var start = this.screenStartCharCount(screen);
    var end = this.screenEndCharCount(screen);
    return offset >= start && offset < end;
  },
  assignScreenProgressAnchors: function() {
    if (!this.screens || !this.screens.length) return;
    if (!this.totalChapterChars) {
      var denominator = Math.max(1, this.screens.length - 1);
      for (var emptyIndex = 0; emptyIndex < this.screens.length; emptyIndex++) {
        this.screens[emptyIndex].progressAnchor = this.screens.length === 1 ? 0 : emptyIndex / denominator;
      }
      return;
    }
    var index = 0;
    var previousAnchor = 0;
    var hasPreviousAnchor = false;
    while (index < this.screens.length) {
      var runStart = index;
      var endChar = this.screenEndCharCount(this.screens[index]);
      index += 1;
      while (index < this.screens.length && this.screenEndCharCount(this.screens[index]) === endChar) {
        index += 1;
      }
      var runEnd = index;
      var count = runEnd - runStart;
      var baseProgress = this.progressForCharCount(endChar);
      var nextProgress = runEnd < this.screens.length
        ? this.progressForCharCount(this.screenEndCharCount(this.screens[runEnd]))
        : 1;
      var previous = hasPreviousAnchor ? previousAnchor : 0;
      var anchors = this.progressAnchorsForScreenRun(
        count,
        baseProgress,
        previous,
        nextProgress,
        runStart === 0,
      );
      for (var runIndex = 0; runIndex < count; runIndex++) {
        var anchor = Math.min(1, Math.max(0, anchors[runIndex]));
        this.screens[runStart + runIndex].progressAnchor = anchor;
        previousAnchor = anchor;
        hasPreviousAnchor = true;
      }
    }
  },
  progressForCharCount: function(charCount) {
    if (!this.totalChapterChars) return 0;
    return Math.min(1, Math.max(0, this.normalizedScreenCount(charCount, 0) / this.totalChapterChars));
  },
  progressAnchorsForScreenRun: function(count, baseProgress, previousProgress, nextProgress, startsChapter) {
    if (count <= 1) return [baseProgress];
    var anchors = [];
    if (nextProgress <= baseProgress && baseProgress > previousProgress) {
      var trailingStep = (baseProgress - previousProgress) / count;
      for (var trailingIndex = 0; trailingIndex < count; trailingIndex++) {
        anchors.push(previousProgress + trailingStep * (trailingIndex + 1));
      }
      return anchors;
    }
    if (baseProgress > previousProgress || startsChapter) {
      anchors.push(baseProgress);
      var gap = Math.max(0, nextProgress - baseProgress);
      var step = gap / count;
      for (var afterBaseIndex = 1; afterBaseIndex < count; afterBaseIndex++) {
        anchors.push(baseProgress + step * afterBaseIndex);
      }
      return anchors;
    }
    var duplicateStep = Math.max(0, nextProgress - previousProgress) / (count + 1);
    for (var duplicateIndex = 0; duplicateIndex < count; duplicateIndex++) {
      anchors.push(previousProgress + duplicateStep * (duplicateIndex + 1));
    }
    return anchors;
  },
  screenProgressAnchor: function(screen) {
    var anchor = Number(screen && screen.progressAnchor);
    if (Number.isFinite(anchor)) return Math.min(1, Math.max(0, anchor));
    return this.progressForCharCount(this.screenEndCharCount(screen));
  },
  progressForScreen: function(screen) {
    return this.screenProgressAnchor(screen);
  },
  mergeSentenceAudioCrossScreenScreens: function(screens) {
    if (!this.mergeCrossScreenSentenceAudioCues || !Array.isArray(screens) || screens.length < 2) return screens || [];
    if (!Array.isArray(this.sentenceAudioCues) || !this.sentenceAudioCues.length) return screens;
    var cues = [];
    for (var cueIndex = 0; cueIndex < this.sentenceAudioCues.length; cueIndex++) {
      var cue = this.sentenceAudioCueForInput(this.sentenceAudioCues[cueIndex]);
      if (cue) cues.push(cue);
    }
    if (!cues.length) return screens;
    cues.sort((a, b) => {
      var startDelta = this.sentenceAudioCueStart(a) - this.sentenceAudioCueStart(b);
      if (startDelta !== 0) return startDelta;
      return this.sentenceAudioCueEnd(a) - this.sentenceAudioCueEnd(b);
    });
    var intervals = [];
    var searchStart = 0;
    for (var i = 0; i < cues.length; i++) {
      var cue = cues[i];
      var first = -1;
      var last = -1;
      var cueStart = this.sentenceAudioCueStart(cue);
      var cueEnd = this.sentenceAudioCueEnd(cue);
      var zeroLengthCue = cueEnd <= cueStart;
      while (searchStart < screens.length) {
        var screenEnd = this.screenMatchableOffset(screens[searchStart], true);
        if (zeroLengthCue) {
          if (cueStart <= screenEnd) break;
        } else if (cueEnd > this.screenMatchableOffset(screens[searchStart], false)) {
          if (cueStart < screenEnd) break;
        }
        searchStart += 1;
      }
      for (var screenIndex = searchStart; screenIndex < screens.length; screenIndex++) {
        var screen = screens[screenIndex];
        var screenStart = this.screenMatchableOffset(screen, false);
        var screenEnd = this.screenMatchableOffset(screen, true);
        if (!this.sentenceAudioCueIntersectsScreen(cue, screen)) {
          if (zeroLengthCue ? cueStart < screenStart : cueEnd <= screenStart) break;
          continue;
        }
        if (first < 0) first = screenIndex;
        last = screenIndex;
        if (zeroLengthCue) {
          if (cueStart < screenEnd) break;
        } else if (cueEnd <= screenEnd) {
          break;
        }
      }
      if (first < 0 || last <= first) continue;
      var canMerge = true;
      for (var mergeIndex = first; mergeIndex <= last; mergeIndex++) {
        if (!screens[mergeIndex].splittable) {
          canMerge = false;
          break;
        }
      }
      if (canMerge) intervals.push({ start: first, end: last });
    }
    if (!intervals.length) return screens;
    intervals.sort(function(a, b) {
      if (a.start !== b.start) return a.start - b.start;
      return a.end - b.end;
    });
    var mergedIntervals = [];
    for (var intervalIndex = 0; intervalIndex < intervals.length; intervalIndex++) {
      var interval = intervals[intervalIndex];
      var current = mergedIntervals[mergedIntervals.length - 1];
      if (current && interval.start <= current.end) {
        current.end = Math.max(current.end, interval.end);
      } else {
        mergedIntervals.push({ start: interval.start, end: interval.end });
      }
    }
    var result = [];
    var cursor = 0;
    for (var mergedIndex = 0; mergedIndex < mergedIntervals.length; mergedIndex++) {
      var merged = mergedIntervals[mergedIndex];
      while (cursor < merged.start) {
        result.push(screens[cursor]);
        cursor += 1;
      }
      result.push(this.mergeScreenRange(screens, merged.start, merged.end));
      cursor = merged.end + 1;
    }
    while (cursor < screens.length) {
      result.push(screens[cursor]);
      cursor += 1;
    }
    return result;
  },
  mergeScreenRange: function(screens, start, end) {
    var parts = screens.slice(start, end + 1);
    var ids = new Set();
    parts.forEach(function(screen) {
      (screen.ids || new Set()).forEach(function(id) { ids.add(id); });
    });
    var first = parts[0];
    var last = parts[parts.length - 1];
    return this.screenDescriptor({
      startCharCount: this.screenStartCharCount(first),
      endCharCount: parts.reduce(function(max, screen) {
        return Math.max(max, this.screenEndCharCount(screen));
      }.bind(this), this.screenEndCharCount(first)),
      startRawCount: this.screenStartRawCount(first),
      endRawCount: parts.reduce(function(max, screen) {
        return Math.max(max, this.screenEndRawCount(screen));
      }.bind(this), this.screenEndRawCount(last)),
      ids: ids,
      splittable: true,
      mediaStop: parts.some(function(screen) { return !!screen.mediaStop; }),
      render: () => {
        var fragment = document.createDocumentFragment();
        parts.forEach(function(screen) {
          fragment.appendChild(screen.render());
        });
        return fragment;
      }
    });
  },
  fitScreensToViewport: function(screens) {
    if (!screens || !screens.length || !this.stage || !this.screen) return screens || [];
    var surelyFits = this.screenFitEstimator();
    var measurement = null;
    var fitted = [];
    try {
      for (var i = 0; i < screens.length; i++) {
        var screen = screens[i];
        screen.fitAssumed = !!(screen.splittable && surelyFits && surelyFits(screen));
        if (!screen.splittable || screen.fitAssumed) {
          fitted.push(screen);
          continue;
        }
        if (!measurement) measurement = this.createScreenMeasurement();
        if (!measurement) return screens;
        if (this.measureScreenFits(screen, measurement)) {
          fitted.push(screen);
          continue;
        }
        var splitScreens = this.splitScreenToViewport(screen, measurement);
        if (splitScreens.length) {
          fitted = fitted.concat(splitScreens);
        } else {
          fitted.push(screen);
        }
      }
    } finally {
      if (measurement && measurement.root && measurement.root.parentNode) {
        measurement.root.parentNode.removeChild(measurement.root);
      }
    }
    return fitted.length ? fitted : screens;
  },
  createScreenMeasurement: function() {
    if (!this.stage || !this.screen || !document.createRange) return null;
    var root = document.createElement('div');
    root.className = 'fushi-vn-screen';
    root.setAttribute('aria-hidden', 'true');
    root.style.position = 'fixed';
    root.style.zIndex = '-1';
    root.style.opacity = '0';
    root.style.pointerEvents = 'none';
    // BUG-1688：量尺必须是真实 `.fushi-vn-screen` 的镜像。原来它固定在 (0,0) 并用
    // `var(--page-width, 100vw) / var(--page-height, 100vh)` 撑开——VN 下这两个变量
    // 从没人写（见 applyViewportVars），恒取 100vw/100vh 整视口，比真实屏盒大出整条
    // chrome 预留带。于是 `measureScreenFits` 判「装得下」的屏，渲到真实盒里首尾行
    // 正好落在被顶栏/底栏覆盖的区域——每一屏都如此，这就是 VN 不可用的直接成因。
    // `.fushi-vn-screen` 是 border-box，把 rect 的宽高原样搬过来即得同一个内容盒。
    var screenBox = this.screen && this.screen.getBoundingClientRect
      ? this.screen.getBoundingClientRect()
      : null;
    // BUG-2575：量尺与真实屏共用 `.fushi-vn-screen` 这个 class，而 `_vnLayoutCss`
    // 里它的 `width: 100% !important; height: 100% !important` 会压过**普通**内联
    // 样式——上面 BUG-1688 那次把 rect 宽高搬进 `root.style.width/height` 其实一直
    // 没生效，量尺仍是 position:fixed 相对视口的 100%（整视口），比真实屏盒（视口
    // 减 chrome 预留带 + 用户上下边距）高出整条预留带。竖排下量尺的列更长、以为
    // 装得下更多字，真屏列更短就多出一列贴左边被 overflow:hidden 裁掉（iOS 实机
    // 竖排最左列切半）；横排则是末行被底栏吃掉。只有以 important 优先级写入才能
    // 让量尺真正等于真实屏盒（属性优先级：内联 important > 样式表 important）。
    if (screenBox && screenBox.width > 0 && screenBox.height > 0) {
      root.style.left = screenBox.left + 'px';
      root.style.top = screenBox.top + 'px';
      root.style.setProperty('width', screenBox.width + 'px', 'important');
      root.style.setProperty('height', screenBox.height + 'px', 'important');
    } else {
      root.style.left = '0';
      root.style.top = '0';
      root.style.setProperty('width', 'var(--page-width, 100vw)', 'important');
      root.style.setProperty('height', 'var(--page-height, 100vh)', 'important');
    }
    var content = document.createElement('div');
    content.className = 'fushi-vn-content';
    root.appendChild(content);
    this.stage.appendChild(root);
    return { root: root, content: content };
  },
  // 返回 `.fushi-vn-screen` 扣掉四边 padding 后的内内容盒，消除 border-box / clientWidth
  // 包含 padding 造成的过估（原测量盒允许正文溢出进页边距甚至被 overflow:hidden 裁切）。
  _screenInnerBox: function(el) {
    if (!el) return null;
    var cs = window.getComputedStyle ? window.getComputedStyle(el) : null;
    var pl = cs ? (parseFloat(cs.paddingLeft) || 0) : 0;
    var pr = cs ? (parseFloat(cs.paddingRight) || 0) : 0;
    var pt = cs ? (parseFloat(cs.paddingTop) || 0) : 0;
    var pb = cs ? (parseFloat(cs.paddingBottom) || 0) : 0;
    var cw = Number(el.clientWidth) || Number(el.offsetWidth) || 0;
    var ch = Number(el.clientHeight) || Number(el.offsetHeight) || 0;
    var rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
    var width = Math.max(0, cw - pl - pr);
    var height = Math.max(0, ch - pt - pb);
    var left = rect ? rect.left + pl : pl;
    var right = rect ? rect.right - pr : left + width;
    var top = rect ? rect.top + pt : pt;
    var bottom = rect ? rect.bottom - pb : top + height;
    if (!width && rect && rect.width) width = Math.max(0, right - left);
    if (!height && rect && rect.height) height = Math.max(0, bottom - top);
    return { left: left, right: right, top: top, bottom: bottom, width: width, height: height };
  },
  _updateScreenScrollable: function(screen, content) {
    if (!this.screen || !this.screen.classList) return;
    var scrollable = false;
    if (screen && !screen.splittable && content) {
      var inner = this._screenInnerBox(this.screen);
      if (inner && inner.width > 0 && inner.height > 0) {
        var sw = Number(content.scrollWidth) || 0;
        var sh = Number(content.scrollHeight) || 0;
        scrollable = sw > inner.width + 1 || sh > inner.height + 1;
      }
    }
    this.screen.classList.toggle('fushi-vn-scrollable', scrollable);
  },
  // 滚轮先滚当前屏里放不下的内容；滚到头（或这屏放得下）返回 false，交给翻屏。
  scrollOverflowingScreen: function(e) {
    var el = this.screen;
    if (!el || !el.classList || !el.classList.contains('fushi-vn-scrollable')) return false;
    var fromY = Math.abs(e.deltaY) >= Math.abs(e.deltaX);
    var delta = fromY ? e.deltaY : e.deltaX;
    if (!delta) return false;
    var alongY = el.scrollHeight > el.clientHeight + 1;
    var before = alongY ? el.scrollTop : el.scrollLeft;
    if (alongY) el.scrollTop = before + delta;
    // 竖排往下滚轮 = 往阅读方向（左）走；触控板横滑本来就是物理左右，不翻号。
    else el.scrollLeft = before + (fromY && this.isVertical() ? -delta : delta);
    return Math.abs((alongY ? el.scrollTop : el.scrollLeft) - before) >= 1;
  },
  measureScreenFits: function(screen, measurement) {
    if (!screen || !measurement || !measurement.content) return true;
    if (measurement.content.replaceChildren) {
      measurement.content.replaceChildren();
    } else {
      while (measurement.content.firstChild) measurement.content.removeChild(measurement.content.firstChild);
    }
    measurement.content.appendChild(screen.render());
    return this.measuredContentFits(measurement);
  },
  // 已经渲染进 [measurement].content 的内容装得下吗（量尺与真实屏共用这一份判据）。
  measuredContentFits: function(measurement) {
    if (this.measurementScrollFits(measurement)) return this.annotationsInsideScreen(measurement);
    var bounds = this.measurementBounds(measurement);
    if (!bounds) return true;
    return this.renderedTextFitsBounds(measurement.content, bounds);
  },
  measurementScrollFits: function(measurement) {
    var root = measurement && measurement.root;
    var content = measurement && measurement.content;
    if (!root || !content) return false;
    var inner = this._screenInnerBox(root);
    var rootWidth = inner ? inner.width : (Number(root.clientWidth) || Number(root.offsetWidth) || 0);
    var rootHeight = inner ? inner.height : (Number(root.clientHeight) || Number(root.offsetHeight) || 0);
    // 跟屏盒比，不跟内容盒自己比：行高比字体内容区矮时（行高 1.1 之类），字的上下沿会伸出
    // 行盒，content.scrollHeight 恒比 clientHeight 大几像素，每一屏都判放不下、一路拆到一字一屏。
    var width = rootWidth || Number(content.clientWidth) || Number(content.offsetWidth) || 0;
    var height = rootHeight || Number(content.clientHeight) || Number(content.offsetHeight) || 0;
    var scrollWidth = Number(content.scrollWidth) || 0;
    var scrollHeight = Number(content.scrollHeight) || 0;
    if (!width || !height || !scrollWidth || !scrollHeight) return false;
    var tolerance = 1;
    return scrollWidth <= width + tolerance && scrollHeight <= height + tolerance;
  },
  measurementBounds: function(measurement) {
    var content = measurement && measurement.content;
    if (!content || !content.getBoundingClientRect) return null;
    var bounds = content.getBoundingClientRect();
    if (!bounds || (!bounds.width && !bounds.height)) {
      bounds = {
        left: 0,
        top: 0,
        right: window.innerWidth || 0,
        bottom: window.innerHeight || 0,
        width: window.innerWidth || 0,
        height: window.innerHeight || 0
      };
    }
    if (!bounds.width && !bounds.height) return null;
    if (measurement.root) {
      var rootInner = this._screenInnerBox(measurement.root);
      if (rootInner && (rootInner.width > 0 || rootInner.height > 0)) {
        var left = Math.max(bounds.left, rootInner.left);
        var right = Math.min(bounds.right, rootInner.right);
        var top = Math.max(bounds.top, rootInner.top);
        var bottom = Math.min(bounds.bottom, rootInner.bottom);
        if (this.isVertical()) {
          bounds = {
            left: left,
            right: right,
            top: rootInner.top,
            bottom: rootInner.bottom,
            width: Math.max(0, right - left),
            height: Math.max(0, rootInner.bottom - rootInner.top)
          };
        } else {
          bounds = {
            left: rootInner.left,
            right: rootInner.right,
            top: top,
            bottom: bottom,
            width: Math.max(0, rootInner.right - rootInner.left),
            height: Math.max(0, bottom - top)
          };
        }
      }
    }
    return bounds;
  },
  // 注音悬在行盒之外，不算进 scrollWidth/Height：正文刚好铺满一屏时，首行（竖排首列）的注音
  // 会伸出屏盒被 overflow:hidden 切掉。连注音一起算的墨迹比内容盒短就一定装得下（渲染时
  // centerScreenInk 会把它摆进盒里）；比内容盒长时不再摆正，这时看注音有没有越过真正裁切的
  // 那条边（屏盒外沿）——伸进页边距不算。
  annotationsInsideScreen: function(measurement) {
    var root = measurement.root;
    var content = measurement.content;
    if (!root || !root.getBoundingClientRect || !content.querySelectorAll) return true;
    var annotations = content.querySelectorAll(window.fushiSelection.rubyAnnotationSelector);
    if (!annotations.length) return true;
    var box = root.getBoundingClientRect();
    if (!box || !box.width || !box.height) return true;
    var vertical = this.isVertical();
    var inner = this._screenInnerBox(root);
    var ink = this.blockInkSpan(content, vertical);
    if (ink.end - ink.start <= (vertical ? inner.width : inner.height) + 2) return true;
    for (var i = 0; i < annotations.length; i++) {
      var rects = annotations[i].getClientRects();
      for (var j = 0; j < rects.length; j++) {
        var r = rects[j];
        if (r.left < box.left - 1 || r.right > box.right + 1 ||
            r.top < box.top - 1 || r.bottom > box.bottom + 1) return false;
      }
    }
    return true;
  },
  renderedTextFitsBounds: function(root, bounds) {
    var walker = this.createWalker(root);
    var range = document.createRange();
    var tolerance = 1;
    var node;
    while (node = walker.nextNode()) {
      if (!(node.textContent || '').trim()) continue;
      range.selectNodeContents(node);
      var rects = Array.from(range.getClientRects ? range.getClientRects() : []);
      for (var i = 0; i < rects.length; i++) {
        var rect = rects[i];
        if (!rect || (!rect.width && !rect.height)) continue;
        if (!this.rectFitsBounds(rect, bounds, tolerance)) {
          if (range.detach) range.detach();
          return false;
        }
      }
    }
    if (range.detach) range.detach();
    return true;
  },
  rectFitsBounds: function(rect, bounds, tolerance) {
    return rect.left >= bounds.left - tolerance &&
      rect.right <= bounds.right + tolerance &&
      rect.top >= bounds.top - tolerance &&
      rect.bottom <= bounds.bottom + tolerance;
  },
  splitScreenToViewport: function(screen, measurement) {
    var items = this.textItemsForScreen(screen);
    if (!items.length) return [];
    var units = this.viewportSplitUnitsForItems(items);
    if (!units.length) return [];
    var sliceScreen = (from, to) => {
      var items = this.textItemsFromViewportUnits(units, from, to);
      return this.screenFromTextItems(items, 0, items.length, screen.ids);
    };
    var result = [];
    var start = 0;
    // 调用方刚量过整屏、装不下：第一屏的断点直接从它的排版里读，不用再排一遍。
    var guess = this.firstOverflowingUnit(units, 0, units.length, measurement);
    while (start < units.length) {
      var end = this.viewportSplitEnd(units, start, guess,
        (to) => this.measureScreenFits(sliceScreen(start, to), measurement), measurement);
      guess = 2 * end - start;
      end = this.viewportSplitKinsokuBoundary(units, start, end);
      result.push(sliceScreen(start, end));
      start = end;
    }
    return result;
  },
  // 从 start 起一屏最多装到哪个单元（不含）：fits(end) 成立而 fits(end + 1) 不成立的那个 end。
  // 每次 fits 都要渲染并强制排版一次，所以不对半瞎猜：把后面的正文一次排出来，从字的位置直接
  // 读出第一个越界的字，再从那里向两边倍增试探；猜中时再量两次就能定下来。guess：第一屏是整段
  // 排版里读出来的断点；之后按上一屏装下的单元数推，只用来少排一些肯定装不下的正文。
  viewportSplitEnd: function(units, start, guess, fits, measurement) {
    var low = start;
    var high = units.length + 1;
    var probe = guess;
    if (start > 0) {
      var limit = Math.min(units.length, guess + ((guess - start) >> 2) + 8);
      if (fits(limit)) {
        if (limit >= units.length) return limit;
        low = limit;
        limit = units.length;
        if (fits(limit)) return limit;
      }
      high = limit;
      probe = this.firstOverflowingUnit(units, start, high, measurement);
    }
    probe = Math.max(low + 1, Math.min(high - 1, probe));
    var up = null;
    for (var step = 1; low + 1 < high; step *= 2) {
      if (fits(probe)) {
        low = probe;
        if (up === false) break;
        up = true;
        probe = Math.min(high - 1, probe + step);
      } else {
        high = probe;
        if (up === true) break;
        up = false;
        probe = Math.max(low + 1, probe - step);
      }
    }
    while (low + 1 < high) {
      var mid = (low + high) >> 1;
      if (fits(mid)) low = mid; else high = mid;
    }
    return Math.max(low, start + 1);
  },
  // 量尺里此刻排着 units[start, end) 且装不下：第一个越出内容盒的字落在哪个单元。
  firstOverflowingUnit: function(units, start, end, measurement) {
    var bounds = this.measurementBounds(measurement);
    if (!bounds) return end;
    var walker = this.createWalker(measurement.content);
    var range = document.createRange();
    var overflows = (node, from, to) => {
      range.setStart(node, from);
      range.setEnd(node, to);
      return Array.prototype.some.call(range.getClientRects(), (rect) =>
        (rect.width || rect.height) && !this.rectFitsBounds(rect, bounds, 1));
    };
    var before = 0;
    var node;
    while (node = walker.nextNode()) {
      if (overflows(node, 0, node.length)) break;
      before += node.length;
    }
    if (!node) return end;
    var low = 0;
    var high = node.length;
    while (low < high) {
      var mid = (low + high) >> 1;
      if (overflows(node, 0, mid + 1)) high = mid; else low = mid + 1;
    }
    before += low;
    for (var i = start; i < end; i++) {
      var items = units[i].items;
      for (var j = 0; j < items.length; j++) before -= items[j].end - items[j].start;
      if (before < 0) return i;
    }
    return end;
  },
  // BUG-2905：二分只认「装得下」，切点落在哪个字上全凭运气——段落恰好多出一个「。」
  // 就切出一屏孤零零的「。」，「…しょうな！」」切成「…しょうな！」+「」」。同一段被切
  // 开时，下一屏不得以行首禁则字开头、本屏不得以开括号收尾（与正文 `line-break:
  // normal` 同一套禁则，做法同排版的「追い出し」：把前一个字带到下一屏）。只往回退、
  // 不往前进，所以退完的屏一定仍装得下。若退过本屏起点都找不到合规切点（连续禁则字比
  // 一整屏还长，如「ーーーー…」「っっっ」「！？！？…」），禁则在本屏内无解：放弃禁则、
  // 用二分得到的最宽切点 end（与浏览器 line-break 遇到无法满足的禁则时照常断开一致），
  // 而不是退到只剩一个单元——那样每屏只放一个字，屏数暴增。end > start，切屏仍有进展。
  viewportSplitKinsokuBoundary: function(units, start, end) {
    if (end >= units.length) return end;
    for (var boundary = end; boundary > start; boundary--) {
      var head = this.viewportSplitUnitEdgeChar(units[boundary], true);
      var tail = this.viewportSplitUnitEdgeChar(units[boundary - 1], false);
      if (!this.isLineStartProhibitedChar(head) && !this.isLineEndProhibitedChar(tail)) return boundary;
    }
    return end;
  },
  viewportSplitUnitEdgeChar: function(unit, first) {
    var items = unit && unit.items;
    if (!items || !items.length) return '';
    var item = items[first ? 0 : items.length - 1];
    return String(item && item.char || '');
  },
  // 与正文 `line-break: normal` 对齐（BUG-2929）：CJ 类（小假名与长音 ー）允许出现在行首 / 屏首，
  // 不在此表；`strict` 才禁它们，见 reader_content_styles.dart 的 gridCss。
  lineStartProhibitedChars: '、。，．,.・：；:;？！?!‼⁇⁈⁉゛゜ヽヾゝゞ々〻－‐゠–〜～' +
    '」』）〕］｝〉》】〙〗〟’”｠»)]}…‥',
  lineEndProhibitedChars: '「『（〔［｛〈《【〘〖〝‘“｟«([{',
  isLineStartProhibitedChar: function(char) {
    return !!char && this.lineStartProhibitedChars.indexOf(char) >= 0;
  },
  isLineEndProhibitedChar: function(char) {
    return !!char && this.lineEndProhibitedChars.indexOf(char) >= 0;
  },
  viewportSplitUnitsForItems: function(items) {
    var units = [];
    for (var i = 0; i < items.length; i++) {
      var item = items[i];
      var rubyRoot = item.rubyRoot || (this.contentStream && this.contentStream.rubyRootForTextNode
        ? this.contentStream.rubyRootForTextNode(item.node)
        : null);
      var last = units[units.length - 1];
      if (rubyRoot && last && last.rubyRoot === rubyRoot) {
        last.items.push(item);
      } else {
        units.push({ rubyRoot: rubyRoot, items: [item] });
      }
    }
    return units;
  },
  textItemsFromViewportUnits: function(units, start, end) {
    var result = [];
    for (var i = start; i < end; i++) {
      Array.prototype.push.apply(result, units[i].items);
    }
    return result;
  },
  textItemsForScreen: function(screen) {
    if (!this.viewportFitTextItems) this.viewportFitTextItems = this.buildTextItems();
    var startRaw = this.screenStartRawCount(screen);
    var endRaw = this.screenEndRawCount(screen);
    var items = this.viewportFitTextItems;
    var startIndex = this.lowerBoundTextItemsByRawStart(items, startRaw);
    var result = [];
    for (var i = startIndex; i < items.length; i++) {
      var item = items[i];
      if (item.chapterRawStart >= endRaw) break;
      if (item.chapterRawEnd <= endRaw) result.push(item);
    }
    return result;
  },
  lowerBoundTextItemsByRawStart: function(items, targetRaw) {
    var low = 0;
    var high = items.length;
    while (low < high) {
      var mid = Math.floor((low + high) / 2);
      if (items[mid].chapterRawStart < targetRaw) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  },
  screenFromTextItems: function(items, start, end, baseIds) {
    var slice = items.slice(start, end);
    var ranges = this.rangesFromItems(slice);
    var ids = new Set(baseIds || []);
    ranges.forEach((range) => {
      this.collectIdsForTextNode(range.node).forEach((id) => ids.add(id));
    });
    var first = slice[0];
    return this.screenDescriptor({
      startCharCount: first.chapterCharStart,
      endCharCount: slice.reduce(function(max, item) {
        return Math.max(max, item.chapterCharEnd);
      }, first.chapterCharStart),
      startRawCount: first.chapterRawStart,
      endRawCount: slice.reduce(function(max, item) {
        return Math.max(max, item.chapterRawEnd);
      }, first.chapterRawStart),
      ids: ids,
      splittable: false,
      mediaStop: false,
      render: () => this.cloneRangesWithOffsets(ranges)
    });
  },
  buildBlockScreens: function() {
    var screens = [];
    var runningEnd = 0;
    var runningRawEnd = 0;
    var sources = this.collectBlockScreenSources(this.sourceRoot);
    for (var i = 0; i < sources.length; i++) {
      let child = sources[i].node;
      var stats = this.statsForSourceNode(child);
      var hasStandaloneMedia = this.containsStandaloneMedia(child);
      if (hasStandaloneMedia && this.isMediaOnlySource(child)) {
        var mediaScreens = this.mediaScreensForSourceNode(child, sources[i].extraIds);
        if (mediaScreens.length) {
          screens = screens.concat(mediaScreens);
          continue;
        }
      }
      var start = stats.hasText ? stats.startChar : runningEnd;
      var end = stats.hasText ? stats.endChar : start;
      var rawStart = stats.hasText ? stats.startRaw : runningRawEnd;
      var rawEnd = stats.hasText ? stats.endRaw : rawStart;
      runningEnd = end;
      runningRawEnd = rawEnd;
      screens.push(this.screenDescriptor({
        startCharCount: start,
        endCharCount: end,
        startRawCount: rawStart,
        endRawCount: rawEnd,
        ids: this.collectIdsForNode(child, sources[i].extraIds),
        splittable: stats.hasText && !hasStandaloneMedia,
        mediaStop: hasStandaloneMedia,
        render: () => {
          var fragment = document.createDocumentFragment();
          fragment.appendChild(this.cloneSourceNodeWithOffsets(child));
          return fragment;
        }
      }));
    }
    return screens;
  },
  collectBlockScreenSources: function(root, inheritedIds) {
    var sources = [];
    var pendingIds = new Set(inheritedIds || []);
    var children = Array.from(root.childNodes || []);
    for (var i = 0; i < children.length; i++) {
      var child = children[i];
      if (!this.isRenderableBlockSource(child)) continue;
      if (child.nodeType === Node.ELEMENT_NODE && this.isSplittableBlockContainer(child)) {
        var nestedIds = this.mergeIds(pendingIds, this.ownIdsForNode(child));
        var nested = this.collectBlockScreenSources(child, nestedIds);
        if (nested.length) {
          sources = sources.concat(nested);
          pendingIds = new Set();
          continue;
        }
      }
      sources.push({
        node: child,
        extraIds: new Set(pendingIds)
      });
      pendingIds = new Set();
    }
    return sources;
  },
  isRenderableBlockSource: function(node) {
    if (!node) return false;
    if (node.nodeType === Node.TEXT_NODE) return !!(node.textContent || '').trim();
    if (node.nodeType !== Node.ELEMENT_NODE) return false;
    if (this.isIgnoredElement(node)) return false;
    return !!((node.textContent || '').trim() || this.containsStandaloneMedia(node));
  },
  isSplittableBlockContainer: function(node) {
    if (!node || node.nodeType !== Node.ELEMENT_NODE) return false;
    var tag = String(node.tagName || '').toLowerCase();
    if (['body', 'section', 'article', 'main', 'div'].indexOf(tag) < 0) return false;
    var candidates = this.renderableBlockChildren(node);
    if (candidates.length > 1) return true;
    return candidates.length === 1
      && candidates[0].nodeType === Node.ELEMENT_NODE
      && this.isSplittableBlockContainer(candidates[0]);
  },
  renderableBlockChildren: function(node) {
    var children = Array.from(node.childNodes || []);
    var result = [];
    for (var i = 0; i < children.length; i++) {
      var child = children[i];
      if (!this.isRenderableBlockSource(child)) continue;
      if (child.nodeType === Node.TEXT_NODE) {
        result.push(child);
        continue;
      }
      var tag = String(child.tagName || '').toLowerCase();
      if (this.isBlockScreenElement(tag) || this.isSplittableBlockContainer(child)) {
        result.push(child);
      }
    }
    return result;
  },
  isBlockScreenElement: function(tag) {
    return [
      'address',
      'aside',
      'blockquote',
      'canvas',
      'details',
      'dialog',
      'dl',
      'fieldset',
      'figcaption',
      'figure',
      'footer',
      'form',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'header',
      'hr',
      'iframe',
      'img',
      'li',
      'object',
      'ol',
      'p',
      'picture',
      'pre',
      'section',
      'svg',
      'table',
      'ul',
      'video'
    ].indexOf(tag) >= 0;
  },
  mergeIds: function(first, second) {
    var merged = new Set();
    (first || new Set()).forEach(function(id) { merged.add(id); });
    (second || new Set()).forEach(function(id) { merged.add(id); });
    return merged;
  },
  ownIdsForNode: function(node) {
    var ids = new Set();
    if (node && node.nodeType === Node.ELEMENT_NODE) {
      var id = node.getAttribute && node.getAttribute('id');
      if (id) ids.add(id);
      var name = node.getAttribute && node.getAttribute('name');
      if (name) ids.add(name);
    }
    return ids;
  },
  buildSentenceScreens: function() {
    this.sentenceAtomicRoots = this.buildSentenceAtomicRoots();
    // BUG-3891：独立单元（插图 / 表格等原子块）先算出来，作为句子切分的硬边界传进
    // buildSentenceUnits——否则不以「。！？」收尾的一句（典型是「……」对白段）会越过插图
    // 把图后的正文吞进同一个句子单元，排序后插图屏落到这句之后、字符区间倒挂，跟随
    // 跨过插图时 pauseAtCrossedMediaScreen 看不见它（插图要等下一句才冒出来）。
    var standaloneUnits = this.buildStandaloneSentenceUnits();
    var units = this.buildSentenceUnits(standaloneUnits)
      .concat(standaloneUnits)
      .sort(function(a, b) {
        if (a.order !== b.order) return a.order - b.order;
        if (a.startRawCount !== b.startRawCount) return a.startRawCount - b.startRawCount;
        return (a.preorder || 0) - (b.preorder || 0);
      });
    var groupSize = this.clampSentenceCount(this.sentencesPerScreen);
    var screens = [];
    var pendingTextUnits = [];
    var flushTextUnits = () => {
      while (pendingTextUnits.length) {
        screens.push(this.screenFromSentenceUnits(pendingTextUnits.splice(0, groupSize)));
      }
    };
    for (var i = 0; i < units.length; i++) {
      var unit = units[i];
      if (unit.standalone) {
        flushTextUnits();
        screens.push(unit);
      } else {
        pendingTextUnits.push(unit);
        if (pendingTextUnits.length >= groupSize) flushTextUnits();
      }
    }
    flushTextUnits();
    return screens;
  },
  screenFromSentenceUnits: function(groupedUnits) {
    let ranges = [];
    let ids = new Set();
    groupedUnits.forEach((unit) => {
      ranges = ranges.concat(unit.ranges);
      unit.ids.forEach((id) => ids.add(id));
    });
    let firstUnit = groupedUnits[0];
    let lastUnit = groupedUnits[groupedUnits.length - 1];
    return this.screenDescriptor({
      startCharCount: firstUnit.startCharCount,
      endCharCount: lastUnit.endCharCount,
      startRawCount: firstUnit.startRawCount,
      endRawCount: lastUnit.endRawCount,
      ids: ids,
      splittable: true,
      mediaStop: groupedUnits.some(function(unit) { return !!unit.mediaStop; }),
      render: () => this.cloneRangesWithOffsets(ranges)
    });
  },
  buildSentenceAtomicRoots: function() {
    var roots = new WeakSet();
    var sources = this.collectBlockScreenSources(this.sourceRoot);
    for (var i = 0; i < sources.length; i++) {
      var source = sources[i].node;
      if (source && source.nodeType === Node.ELEMENT_NODE && this.containsStandaloneMedia(source)) {
        roots.add(source);
      }
    }
    return roots;
  },
  buildStandaloneSentenceUnits: function() {
    var units = [];
    var sources = this.collectBlockScreenSources(this.sourceRoot);
    for (var i = 0; i < sources.length; i++) {
      let child = sources[i].node;
      if (child.nodeType === Node.TEXT_NODE && !(child.textContent || '').trim()) continue;
      if (child.nodeType === Node.ELEMENT_NODE && this.isIgnoredElement(child)) continue;
      var stats = this.statsForSourceNode(child);
      var atomic = this.sentenceAtomicRoots && this.sentenceAtomicRoots.has(child);
      if (!atomic && stats.hasText) continue;
      if (atomic && this.isMediaOnlySource(child)) {
        var mediaUnits = this.mediaScreensForSourceNode(child, sources[i].extraIds);
        if (mediaUnits.length) {
          units = units.concat(mediaUnits);
          continue;
        }
      }
      var position = stats.hasText ? stats : this.sourcePositionForNode(child, i);
      var hasStandaloneMedia = child.nodeType === Node.ELEMENT_NODE && this.containsStandaloneMedia(child);
      units.push(this.screenDescriptor({
        standalone: true,
        order: this.sourceOrderForNode(child),
        preorder: this.sourcePreorderForNode(child),
        startCharCount: position.startChar,
        endCharCount: position.endChar,
        startRawCount: position.startRaw,
        endRawCount: position.endRaw,
        ids: this.collectIdsForNode(child, sources[i].extraIds),
        splittable: false,
        mediaStop: hasStandaloneMedia,
        render: () => {
          var fragment = document.createDocumentFragment();
          fragment.appendChild(this.cloneSourceNodeWithOffsets(child));
          return fragment;
        }
      }));
    }
    return units;
  },
  sourcePositionForNode: function(node, fallbackOrder) {
    var stats = this.statsForSourceNode(node);
    if (stats.hasText) return stats;
    if (this.contentStream && typeof this.contentStream.sourcePositionForNode === 'function') {
      return this.contentStream.sourcePositionForNode(node);
    }
    return { hasText: false, startChar: 0, endChar: 0, startRaw: 0, endRaw: 0 };
  },
  containsStandaloneMedia: function(root) {
    if (this.contentStream && typeof this.contentStream.containsStandaloneMedia === 'function') {
      return this.contentStream.containsStandaloneMedia(root);
    }
    if (!root || root.nodeType !== Node.ELEMENT_NODE) return false;
    var tag = String(root.tagName || '').toLowerCase();
    if (this.isStandaloneMediaTag(tag)) return true;
    return !!(root.querySelector && root.querySelector('img, svg, image, video, canvas, audio, picture, table, iframe, object, embed'));
  },
  isStandaloneMediaTag: function(tag) {
    return [
      'img',
      'svg',
      'image',
      'video',
      'canvas',
      'audio',
      'picture',
      'table',
      'iframe',
      'object',
      'embed'
    ].indexOf(tag) >= 0;
  },
  isMediaOnlySource: function(root) {
    return this.containsStandaloneMedia(root) && !(root && String(root.textContent || '').trim());
  },
  mediaUnitsForSourceNode: function(root) {
    if (!this.contentStream || typeof this.contentStream.mediaUnits !== 'function') return [];
    return this.contentStream.mediaUnits().filter((unit) => this.isDescendantOf(unit.mediaNode || unit.node, root));
  },
  mediaScreensForSourceNode: function(root, extraIds) {
    var units = this.mediaUnitsForSourceNode(root);
    var result = [];
    for (var i = 0; i < units.length; i++) {
      result.push(this.screenFromMediaUnit(units[i], extraIds));
    }
    return result;
  },
  screenFromMediaUnit: function(unit, extraIds) {
    var ids = this.mergeIds(extraIds || new Set(), unit.ids || new Set());
    return this.screenDescriptor({
      standalone: true,
      order: unit.sourceOrder,
      preorder: unit.preorder,
      startCharCount: unit.startChar,
      endCharCount: unit.endChar,
      startRawCount: unit.startRaw,
      endRawCount: unit.endRaw,
      ids: ids,
      splittable: false,
      mediaStop: true,
      render: () => {
        var fragment = document.createDocumentFragment();
        fragment.appendChild(this.cloneMediaUnit(unit));
        return fragment;
      }
    });
  },
  cloneMediaUnit: function(unit) {
    var renderSource = this.renderSourceForMediaUnit(unit);
    if (!unit || renderSource === unit.renderRoot) {
      return this.cloneSourceNodeWithOffsets(renderSource);
    }
    var renderRoot = unit.renderRoot;
    var mediaNode = unit.mediaNode || unit.node;
    var path = [];
    var current = mediaNode;
    while (current && current !== renderRoot) {
      path.unshift(current);
      current = current.parentNode;
    }
    if (!renderRoot || current !== renderRoot) return this.cloneSourceNodeWithOffsets(mediaNode);
    var rootClone = renderRoot.cloneNode ? renderRoot.cloneNode(false) : document.createElement(renderRoot.tagName.toLowerCase());
    var parentClone = rootClone;
    for (var i = 0; i < path.length; i++) {
      var source = path[i];
      if (source === mediaNode) {
        parentClone.appendChild(this.cloneSourceNodeWithOffsets(source));
      } else {
        var clone = source.cloneNode ? source.cloneNode(false) : document.createElement(source.tagName.toLowerCase());
        parentClone.appendChild(clone);
        parentClone = clone;
      }
    }
    return rootClone;
  },
  renderSourceForMediaUnit: function(unit) {
    if (!unit || unit.renderRoot === unit.mediaNode) return unit && unit.renderRoot;
    var units = this.contentStream && typeof this.contentStream.mediaUnits === 'function'
      ? this.contentStream.mediaUnits()
      : [];
    var sharedRootCount = units.filter(function(candidate) {
      return candidate.renderRoot === unit.renderRoot;
    }).length;
    return sharedRootCount <= 1 ? unit.renderRoot : unit.mediaNode;
  },
  // items[i] 是不是句末标点：判据与取句共用 fushiSelection.isSentenceDelimiterAt（NO.11 的句点不断）。
  isSentenceEndItem: function(items, i) {
    if (this.sentenceDelimiters.indexOf(items[i].char) < 0) return false;
    var prev = i > 0 ? items[i - 1].char : ' ';
    var next = i + 1 < items.length ? items[i + 1].char : '';
    return window.fushiSelection.isSentenceDelimiterAt(prev + items[i].char + next, prev.length);
  },
  buildSentenceUnits: function(standaloneUnits) {
    var items = this.buildTextItems();
    if (!items.length) return [];
    var units = [];
    var unitStart = 0;
    var dialogueDepth = 0;
    var segmenterBoundaries = this.sentenceSegmenterBoundaryIndexes(items);
    // BUG-3891：独立单元在原文里的位置是句子切分的硬边界（见 buildSentenceScreens）。
    var breaks = (Array.isArray(standaloneUnits) ? standaloneUnits : [])
      .map((unit) => ({
        start: this.screenStartRawCount(unit),
        end: this.screenEndRawCount(unit)
      }))
      .sort(function(a, b) { return a.start - b.start; });
    var breakCursor = 0;
    for (var i = 0; i < items.length; i++) {
      if (i > 0 && breakCursor < breaks.length) {
        var prevEnd = items[i - 1].chapterRawEnd;
        var nextStart = items[i].chapterRawStart;
        while (breakCursor < breaks.length && breaks[breakCursor].start < prevEnd) breakCursor += 1;
        var crossed = false;
        while (breakCursor < breaks.length && breaks[breakCursor].end <= nextStart) {
          crossed = true;
          breakCursor += 1;
        }
        if (crossed && i > unitStart) {
          this.pushSentenceUnit(units, items, unitStart, i);
          unitStart = i;
          dialogueDepth = 0;
        }
      }
      var char = items[i].char;
      var split = false;
      if (this.preserveDialogue && (char === '「' || char === '『')) {
        dialogueDepth += 1;
      } else if (this.preserveDialogue && (char === '」' || char === '』')) {
        if (dialogueDepth > 0) dialogueDepth -= 1;
        if (dialogueDepth === 0) split = true;
      } else if (this.isSentenceEndItem(items, i) && (!this.preserveDialogue || dialogueDepth === 0)) {
        split = true;
      } else if (!this.preserveDialogue && segmenterBoundaries && segmenterBoundaries.has(i + 1)) {
        split = true;
      }
      if (split) {
        this.pushSentenceUnit(units, items, unitStart, i + 1);
        unitStart = i + 1;
      }
    }
    this.pushSentenceUnit(units, items, unitStart, items.length);
    return units;
  },
  sentenceSegmenterBoundaryIndexes: function(items) {
    if (this.preserveDialogue || typeof Intl === 'undefined' || typeof Intl.Segmenter !== 'function') return null;
    try {
      var text = items.map(function(item) { return item.char; }).join('');
      var segmenter = new Intl.Segmenter(undefined, { granularity: 'sentence' });
      var boundaries = new Set();
      var cursor = 0;
      for (var segment of segmenter.segment(text)) {
        cursor += Array.from(segment.segment || '').length;
        if (cursor > 0) boundaries.add(cursor);
      }
      return boundaries.size ? boundaries : null;
    } catch (_error) {
      return null;
    }
  },
  pushSentenceUnit: function(units, items, start, end) {
    if (start >= end) return;
    var slice = items.slice(start, end);
    var text = slice.map(function(item) { return item.char; }).join('');
    if (!text.trim()) return;
    var ranges = this.rangesFromItems(slice);
    var ids = new Set();
    ranges.forEach((range) => {
      this.collectIdsForTextNode(range.node).forEach((id) => ids.add(id));
    });
    units.push({
      standalone: false,
      ranges: ranges,
      ids: ids,
      order: ranges.reduce(function(min, range) {
        return Math.min(min, range.order);
      }, Number.POSITIVE_INFINITY),
      startCharCount: slice[0].chapterCharStart,
      endCharCount: slice.reduce(function(max, item) {
        return Math.max(max, item.chapterCharEnd);
      }, slice[0].chapterCharStart),
      startRawCount: slice[0].chapterRawStart,
      endRawCount: slice.reduce(function(max, item) {
        return Math.max(max, item.chapterRawEnd);
      }, slice[0].chapterRawStart)
    });
  },
  buildTextItems: function() {
    if (this.contentStream && typeof this.contentStream.textItems === 'function') {
      var streamItems = this.contentStream.textItems();
      return streamItems.filter((item) => !this.isSentenceAtomicTextNode(item.node));
    }
    return [];
  },
  sourceOrderForTextNode: function(node) {
    if (this.contentStream && typeof this.contentStream.sourceOrderForTextNode === 'function') {
      return this.contentStream.sourceOrderForTextNode(node);
    }
    return 0;
  },
  isSentenceAtomicTextNode: function(node) {
    if (!this.sentenceAtomicRoots) return false;
    var current = node;
    while (current && current !== this.sourceRoot) {
      if (this.sentenceAtomicRoots.has(current)) return true;
      current = current.parentNode;
    }
    return false;
  },
  sourceOrderForNode: function(node) {
    if (this.contentStream && typeof this.contentStream.sourceOrderForNode === 'function') {
      return this.contentStream.sourceOrderForNode(node);
    }
    return 0;
  },
  sourcePreorderForNode: function(node) {
    if (this.contentStream && typeof this.contentStream.sourcePreorderForNode === 'function') {
      return this.contentStream.sourcePreorderForNode(node);
    }
    return 0;
  },
  rangesFromItems: function(items) {
    var ranges = [];
    for (var i = 0; i < items.length; i++) {
      var item = items[i];
      var rubyRoot = item.rubyRoot || (this.contentStream && this.contentStream.rubyRootForTextNode
        ? this.contentStream.rubyRootForTextNode(item.node)
        : null);
      if (rubyRoot) {
        var rubyStats = this.statsForSourceNode(rubyRoot);
        var lastRuby = ranges[ranges.length - 1];
        if (lastRuby && lastRuby.rubyRoot === rubyRoot) {
          lastRuby.end = item.end;
          lastRuby.endCharCount = rubyStats.hasText ? rubyStats.endChar : Math.max(lastRuby.endCharCount, item.chapterCharEnd);
          lastRuby.chapterRawEnd = rubyStats.hasText ? rubyStats.endRaw : Math.max(lastRuby.chapterRawEnd, item.chapterRawEnd);
          continue;
        }
        ranges.push({
          node: item.node,
          rubyRoot: rubyRoot,
          order: item.order,
          start: item.start,
          end: item.end,
          chapterCharStart: rubyStats.hasText ? rubyStats.startChar : item.chapterCharStart,
          chapterRawStart: rubyStats.hasText ? rubyStats.startRaw : item.chapterRawStart,
          chapterRawEnd: rubyStats.hasText ? rubyStats.endRaw : item.chapterRawEnd,
          endCharCount: rubyStats.hasText ? rubyStats.endChar : item.chapterCharEnd
        });
        continue;
      }
      var last = ranges[ranges.length - 1];
      if (last && last.node === item.node && last.end === item.start) {
        last.end = item.end;
        last.endCharCount = Math.max(last.endCharCount, item.chapterCharEnd);
        last.chapterRawEnd = Math.max(last.chapterRawEnd, item.chapterRawEnd);
      } else {
        ranges.push({
          node: item.node,
          order: item.order,
          start: item.start,
          end: item.end,
          chapterCharStart: item.chapterCharStart,
          chapterRawStart: item.chapterRawStart,
          chapterRawEnd: item.chapterRawEnd,
          endCharCount: item.chapterCharEnd
        });
      }
    }
    return ranges;
  },
  clampSentenceCount: function(value) {
    var parsed = Number(value);
    if (!Number.isFinite(parsed)) return 1;
    return Math.min(12, Math.max(1, Math.floor(parsed)));
  },
  statsForSourceNode: function(root) {
    if (this.contentStream && typeof this.contentStream.statsForNode === 'function') {
      return this.contentStream.statsForNode(root);
    }
    return { hasText: false, startChar: 0, endChar: 0, startRaw: 0, endRaw: 0 };
  },
  isDescendantOf: function(node, root) {
    var current = node;
    while (current) {
      if (current === root) return true;
      current = current.parentNode;
    }
    return false;
  },
  collectIdsForNode: function(root, extraIds) {
    var ids = new Set(extraIds || []);
    var visit = function(node) {
      if (node.nodeType === Node.ELEMENT_NODE) {
        var id = node.getAttribute && node.getAttribute('id');
        if (id) ids.add(id);
        var name = node.getAttribute && node.getAttribute('name');
        if (name) ids.add(name);
      }
      var children = node.childNodes || [];
      for (var i = 0; i < children.length; i++) visit(children[i]);
    };
    visit(root);
    return ids;
  },
  collectIdsForTextNode: function(node) {
    var ids = new Set();
    var current = node.parentNode;
    while (current && current !== this.sourceRoot) {
      if (current.nodeType === Node.ELEMENT_NODE) {
        var id = current.getAttribute && current.getAttribute('id');
        if (id) ids.add(id);
        var name = current.getAttribute && current.getAttribute('name');
        if (name) ids.add(name);
      }
      current = current.parentNode;
    }
    return ids;
  },
  cloneSourceNodeWithOffsets: function(sourceNode) {
    if (sourceNode.nodeType === Node.TEXT_NODE) {
      var cloneText = document.createTextNode(sourceNode.textContent || '');
      var charOffset = this.sourceTextOffsetForNode(sourceNode);
      var rawOffset = this.sourceTextRawOffsetForNode(sourceNode);
      if (charOffset !== undefined || rawOffset !== undefined) {
        this.rangeMap.registerCloneTextOffset(cloneText, charOffset, rawOffset);
      }
      return cloneText;
    }
    if (sourceNode.nodeType !== Node.ELEMENT_NODE && sourceNode.nodeType !== Node.DOCUMENT_FRAGMENT_NODE) {
      return sourceNode.cloneNode ? sourceNode.cloneNode(true) : document.createTextNode('');
    }
    if (sourceNode.nodeType === Node.ELEMENT_NODE && this.isDiscardedCloneElement(sourceNode)) {
      return document.createDocumentFragment();
    }
    var clone = sourceNode.cloneNode ? sourceNode.cloneNode(false) : document.createElement(sourceNode.tagName.toLowerCase());
    var children = Array.from(sourceNode.childNodes || []);
    for (var i = 0; i < children.length; i++) {
      clone.appendChild(this.cloneSourceNodeWithOffsets(children[i]));
    }
    return clone;
  },
  sourceTextOffsetForNode: function(node) {
    if (!this.contentStream || !this.contentStream.sourceTextOffsets) return undefined;
    return this.contentStream.sourceTextOffsets.get(node);
  },
  sourceTextRawOffsetForNode: function(node) {
    if (!this.contentStream || !this.contentStream.sourceTextRawOffsets) return undefined;
    return this.contentStream.sourceTextRawOffsets.get(node);
  },
  cloneRangesWithOffsets: function(ranges) {
    var fragment = document.createDocumentFragment();
    var cloneMap = new WeakMap();
    var clonePreorder = new WeakMap();
    var clonedRubyRoots = new WeakSet();
    var insertedInlineMedia = new WeakSet();
    var boundsByRoot = [];
    var mediaNodeEntries = null;
    var topLevelSourceNodeFor = (sourceNode) => {
      var current = sourceNode;
      while (current && current.parentNode && current.parentNode !== this.sourceRoot) {
        current = current.parentNode;
      }
      return current || sourceNode;
    };
    var boundsForRoot = (root) => {
      for (var i = 0; i < boundsByRoot.length; i++) {
        if (boundsByRoot[i].root === root) return boundsByRoot[i];
      }
      var bounds = { root: root, min: Number.POSITIVE_INFINITY, max: Number.NEGATIVE_INFINITY, ranges: [] };
      boundsByRoot.push(bounds);
      return bounds;
    };
    var recordRangeBounds = (range) => {
      var sourceNode = range.rubyRoot || range.node;
      if (!sourceNode) return;
      var root = topLevelSourceNodeFor(sourceNode);
      var preorder = this.sourcePreorderForNode(sourceNode);
      var bounds = boundsForRoot(root);
      bounds.min = Math.min(bounds.min, preorder);
      bounds.max = Math.max(bounds.max, preorder);
      bounds.ranges.push(range);
    };
    ranges.forEach(recordRangeBounds);
    var appendCloneInSourceOrder = (parentClone, cloneNode, preorder) => {
      clonePreorder.set(cloneNode, preorder);
      if (parentClone && parentClone.childNodes && parentClone.insertBefore) {
        var children = Array.from(parentClone.childNodes);
        for (var i = 0; i < children.length; i++) {
          var childPreorder = clonePreorder.get(children[i]);
          if (childPreorder !== undefined && childPreorder > preorder) {
            parentClone.insertBefore(cloneNode, children[i]);
            return;
          }
        }
      }
      parentClone.appendChild(cloneNode);
    };
    var ensureElementClone = (sourceElement) => {
      if (cloneMap.has(sourceElement)) return cloneMap.get(sourceElement);
      var clone = sourceElement.cloneNode ? sourceElement.cloneNode(false) : document.createElement(sourceElement.tagName.toLowerCase());
      cloneMap.set(sourceElement, clone);
      var preorder = this.sourcePreorderForNode(sourceElement);
      var parent = sourceElement.parentNode;
      if (!parent || parent === this.sourceRoot) {
        appendCloneInSourceOrder(fragment, clone, preorder);
      } else {
        appendCloneInSourceOrder(ensureElementClone(parent), clone, preorder);
      }
      return clone;
    };
    var appendCloneUnderSourceParent = (sourceNode, cloneNode) => {
      var parent = sourceNode.parentNode;
      var preorder = this.sourcePreorderForNode(sourceNode);
      if (!parent || parent === this.sourceRoot) {
        appendCloneInSourceOrder(fragment, cloneNode, preorder);
      } else {
        appendCloneInSourceOrder(ensureElementClone(parent), cloneNode, preorder);
      }
    };
    var isInlineMediaNodeForRangeClone = (sourceNode, contextRoot) => {
      return !!(
        this.contentStream &&
        typeof this.contentStream.isInlineMediaNode === 'function' &&
        this.contentStream.isInlineMediaNode(sourceNode, contextRoot)
      );
    };
    var appendInlineMediaClone = (sourceNode) => {
      if (insertedInlineMedia.has(sourceNode)) return;
      insertedInlineMedia.add(sourceNode);
      appendCloneUnderSourceParent(sourceNode, this.cloneSourceNodeWithOffsets(sourceNode));
    };
    var hasVisibleTextBetweenPreorder = (root, start, end) => {
      if (this.contentStream && typeof this.contentStream.hasVisibleTextBetweenPreorder === 'function') {
        return this.contentStream.hasVisibleTextBetweenPreorder(root, start, end);
      }
      var found = false;
      var visit = (sourceNode) => {
        if (found || !sourceNode) return;
        if (sourceNode.nodeType === Node.TEXT_NODE) {
          var preorder = this.sourcePreorderForNode(sourceNode);
          if (preorder > start && preorder < end && !this.isIgnoredElement(sourceNode) && String(sourceNode.textContent || '').trim()) {
            found = true;
          }
          return;
        }
        var children = Array.from(sourceNode.childNodes || []);
        for (var i = 0; i < children.length; i++) visit(children[i]);
      };
      visit(root);
      return found;
    };
    var mediaNodesForRangeClone = () => {
      if (mediaNodeEntries !== null) return mediaNodeEntries;
      mediaNodeEntries = this.contentStream && typeof this.contentStream.mediaNodes === 'function'
        ? this.contentStream.mediaNodes()
        : [];
      return mediaNodeEntries;
    };
    var mediaNodeForEntry = (entry) => entry && entry.node ? entry.node : entry;
    var mediaPreorderForEntry = (entry) => {
      var value = Number(entry && entry.preorder);
      if (Number.isFinite(value)) return value;
      return this.sourcePreorderForNode(mediaNodeForEntry(entry));
    };
    var rangeStartsAtSourceBoundary = (bounds) => {
      return bounds.ranges.some((range) => {
        var sourceNode = range.rubyRoot || range.node;
        return this.sourcePreorderForNode(sourceNode) === bounds.min && (range.rubyRoot || range.start <= 0);
      });
    };
    var rangeEndsAtSourceBoundary = (bounds) => {
      return bounds.ranges.some((range) => {
        var sourceNode = range.rubyRoot || range.node;
        var textLength = range.node && range.node.textContent ? range.node.textContent.length : 0;
        return this.sourcePreorderForNode(sourceNode) === bounds.max && (range.rubyRoot || range.end >= textLength);
      });
    };
    var appendInlineMediaForBounds = (bounds) => {
      var entries = mediaNodesForRangeClone();
      if (!entries.length) return;
      var startsAtBoundary = rangeStartsAtSourceBoundary(bounds);
      var endsAtBoundary = rangeEndsAtSourceBoundary(bounds);
      for (var i = 0; i < entries.length; i++) {
        var sourceNode = mediaNodeForEntry(entries[i]);
        if (!sourceNode || !this.isDescendantOf(sourceNode, bounds.root)) continue;
        var preorder = mediaPreorderForEntry(entries[i]);
        var insideRange = preorder > bounds.min && preorder < bounds.max;
        var leadingBoundary = startsAtBoundary &&
          preorder < bounds.min &&
          !hasVisibleTextBetweenPreorder(bounds.root, preorder, bounds.min);
        var trailingBoundary = endsAtBoundary &&
          preorder > bounds.max &&
          !hasVisibleTextBetweenPreorder(bounds.root, bounds.max, preorder);
        if (
          (insideRange || leadingBoundary || trailingBoundary) &&
          isInlineMediaNodeForRangeClone(sourceNode, bounds.root)
        ) {
          appendInlineMediaClone(sourceNode);
        }
      }
    };
    for (var i = 0; i < ranges.length; i++) {
      var range = ranges[i];
      if (range.rubyRoot) {
        if (clonedRubyRoots.has(range.rubyRoot)) continue;
        clonedRubyRoots.add(range.rubyRoot);
        appendCloneUnderSourceParent(range.rubyRoot, this.cloneSourceNodeWithOffsets(range.rubyRoot));
        continue;
      }
      var text = (range.node.textContent || '').slice(range.start, range.end);
      if (!text) continue;
      var cloneText = document.createTextNode(text);
      this.rangeMap.registerCloneTextOffset(cloneText, range.chapterCharStart, range.chapterRawStart);
      var parent = range.node.parentNode;
      if (!parent || parent === this.sourceRoot) {
        appendCloneInSourceOrder(fragment, cloneText, this.sourcePreorderForNode(range.node));
      } else {
        appendCloneInSourceOrder(ensureElementClone(parent), cloneText, this.sourcePreorderForNode(range.node));
      }
    }
    boundsByRoot.forEach((bounds) => {
      if (Number.isFinite(bounds.min) && Number.isFinite(bounds.max)) {
        appendInlineMediaForBounds(bounds);
      }
    });
    return fragment;
  },
  setupReaderImage: function(element, src, wrap, blurElement) {
    return window.fushiReaderMediaSemantics.setupReaderImage(element, src, {
      blurImages: C.blurImages,
      imageBridge: window.FushiReaderImage,
      wrap: wrap,
      blurElement: blurElement
    });
  },
  setupReaderImages: function(root) {
    var scope = root || this.screen;
    // TODO-1085 (BUG-513): VN images originally never received the `.block-img`
    // class that the shared reader CSS
    // (reader_content_styles.dart) needs to give an image a page-sized centred
    // box. Without it they fell through to `img:not(.block-img){max-width:100%}`,
    // whose 100% resolves against the shrink-to-fit `.fushi-vn-content` flex item
    // and collapses to a few px. Promote large standalone images to `.block-img`
    // (+ `.block-img-wrapper` for centering) exactly like the paginated shell's
    // _sharedInitImages, so `--fushi-image-max-width/height` (set by
    // applyImageMaxVars) drive their size. Gaiji glyph images are left inline.
    this.promoteBlockImages(scope);
    return window.fushiReaderMediaSemantics.setupReaderImages(scope, {
      blurImages: C.blurImages,
      imageBridge: window.FushiReaderImage,
      waitForImages: false
    });
  },
  promoteBlockImages: function(scope) {
    if (!scope || !scope.querySelectorAll) return;
    var svgs = Array.from(scope.querySelectorAll('svg'));
    for (var s = 0; s < svgs.length; s++) {
      var svg = svgs[s];
      if (svg.classList.contains('gaiji') || svg.classList.contains('gaiji-line')) continue;
      if (svg.classList.contains('block-img') || svg.closest('.block-img-wrapper')) continue;
      var svgImage = svg.querySelector('image');
      if (!svgImage) continue;
      if (svg.getAttribute('preserveAspectRatio') === 'none') {
        svg.setAttribute('preserveAspectRatio', 'xMidYMid meet');
      }
      var iw = parseFloat(svgImage.getAttribute('width')) || 0;
      var ih = parseFloat(svgImage.getAttribute('height')) || 0;
      if (iw <= 256 && ih <= 256) {
        var vb = (svg.getAttribute('viewBox') || '').split(/[ ,]+/);
        iw = parseFloat(vb[2]) || iw;
        ih = parseFloat(vb[3]) || ih;
      }
      if (iw > 256 || ih > 256) {
        svg.classList.add('block-img');
        this.wrapBlockImage(svg);
      }
    }
    var imgs = Array.from(scope.querySelectorAll('img'));
    for (var i = 0; i < imgs.length; i++) {
      var img = imgs[i];
      if (img.classList.contains('gaiji') || img.classList.contains('gaiji-line')) continue;
      if (img.classList.contains('block-img') || img.closest('.block-img-wrapper')) continue;
      if (this.isLargeScreenImage(img)) {
        img.classList.add('block-img');
        this.wrapBlockImage(img);
      } else if (img.complete === false) {
        this.promoteBlockImageWhenLoaded(img);
      }
    }
  },
  // 与切屏归类同一把尺子（内容流的 isLargeImage：真实尺寸，没加载完时认 width / height 属性）。
  isLargeScreenImage: function(img) {
    var isLargeImage = window.fushiReaderVnContentStream &&
      window.fushiReaderVnContentStream.isLargeImage;
    if (typeof isLargeImage === 'function') return isLargeImage(img);
    return (img.naturalWidth || 0) > 256 || (img.naturalHeight || 0) > 256;
  },
  // 首屏不再等图片：屏上的克隆可能还没加载完，那时拿不到真实尺寸、升不了 block-img。
  // 等它自己 load 后补升（与分页 shell 的 _fushiClassifyBlockImg 同一做法）；这期间已经
  // 换屏的克隆不在 this.screen 里，直接丢弃。
  promoteBlockImageWhenLoaded: function(img) {
    var self = this;
    img.addEventListener('load', function() {
      if (!self.screen || !self.screen.contains(img)) return;
      if (img.classList.contains('block-img') || img.closest('.block-img-wrapper')) return;
      if (!self.isLargeScreenImage(img)) return;
      img.classList.add('block-img');
      self.wrapBlockImage(img);
      window.fushiReaderMediaSemantics.setupReaderImage(img);
    }, { once: true });
  },
  wrapBlockImage: function(element) {
    var parent = element.parentNode;
    if (!parent) return;
    if (parent.classList && parent.classList.contains('block-img-wrapper')) return;
    R.wrapBlockImage(element);
  },
  renderInitialScreen: function() {
    var locate = () => {
      var index = -1;
      if (this.initialFragment) {
        index = this.screenIndexForFragment(this.initialFragment);
      }
      // BUG-2576：fragment 在屏表里查无（id 落在收不进 screen.ids 的元素上）时不再
      // 硬落第 0 屏，退回进度锚；进度走 restore 口径（>= 0.99 = 章末）。
      if (index < 0 && this.initialProgress > 0) {
        index = this.screenIndexForRestoreProgress(this.initialProgress);
      }
      return Math.max(0, index);
    };
    var index = locate();
    this.renderScreen(index, !!this.initialFragment || index !== 0 || this.revealSpeed <= 0 || this.initialProgress > 0, locate);
  },
  // 屏表里与 slice 的原文区间相交的第一屏（last = true 时最后一屏）；查无返回 -1。
  screenIndexForSlice: function(slice, last) {
    var startRaw = this.screenStartRawCount(slice);
    var endRaw = this.screenEndRawCount(slice);
    var found = -1;
    for (var i = 0; i < this.screens.length; i++) {
      var screen = this.screens[i];
      if (this.screenEndRawCount(screen) <= startRaw || this.screenStartRawCount(screen) >= endRaw) continue;
      found = i;
      if (!last) break;
    }
    return found;
  },
  // locate：在当前屏表里重新算出目标屏的函数。显示时才发现这一屏估错、屏表已重切的话，
  // 按它重新定位；不给就落在原来那一屏正文的开头。凡是冲着某个位置来的（恢复、章末、
  // 搜索、跟读）都要给，否则会停在那一段的第一屏而不是目标所在的那一屏。
  renderScreen: function(index, fullyRevealed, locate) {
    if (!this.screens.length) return;
    var safeIndex = Math.min(Math.max(0, index), this.screens.length - 1);
    // renderScreen 会替换 DOM（同屏重建也一样），先清理仍引用旧节点的选区。
    // 旧节点即将销毁，不能沿用连续滚动的拖选保护；完整清理也通知 Flutter。
    // reveal 与 limit 不进这里，不应结束仍依附当前正文的拖选。
    var selection = window.fushiSelection;
    if (selection && typeof selection.clearSelection === 'function') {
      selection.clearSelection();
    }
    // 换屏后鼠标下面是新的字：复位悬停查词的去重锚，鼠标位置留着。
    if (typeof window.__fushiResetHoverAnchor === 'function') {
      window.__fushiResetHoverAnchor();
    }
    this.clearRevealTimer();
    this.clearRevealRange();
    // 屏盒是同一个滚动容器：换到另一屏要从头看，不能沿用上一屏的滚动量；同屏重排保留。
    if (safeIndex !== this.currentScreenIndex) {
      this.screen.scrollTop = 0;
      this.screen.scrollLeft = 0;
    }
    this.currentScreenIndex = safeIndex;
    this.clearCurrentSentenceAudioScreenTargets();
    if (this.screen.replaceChildren) {
      this.screen.replaceChildren();
    } else {
      while (this.screen.firstChild) this.screen.removeChild(this.screen.firstChild);
    }
    var content = document.createElement('div');
    content.className = 'fushi-vn-content';
    var shown = this.screens[safeIndex];
    content.appendChild(shown.render());
    this.screen.appendChild(content);
    if (!this.confirmScreenFits(safeIndex, content)) {
      var confirmed = locate ? locate() : -1;
      if (confirmed < 0) confirmed = this.screenIndexForSlice(shown, false);
      this.renderScreen(confirmed < 0 ? safeIndex : confirmed, fullyRevealed, locate);
      return;
    }
    this.prewrapScreenSentenceAudioCues();
    this._updateScreenScrollable(this.screens[safeIndex], content);
    this.centerScreenInk(content);
    if (fullyRevealed || this.revealSpeed <= 0) {
      this.revealComplete = true;
    } else {
      this.hideCurrentScreenForReveal();
    }
    this.setupReaderImages(this.screen);
    this.buildNodeOffsets();
    // 换屏后窄条层按新屏重画（旧屏的 Range 已游离，新屏的位置要重量）。
    if (window.__fushiLanes) window.__fushiLanes.repaint();
    if (this.revealComplete) this.applyCurrentScreenHighlights();
    if (this.revealComplete) this.refreshSentenceAudioCuePresentation();
    if (this.revealComplete) this.applyActiveSelectorCue();
    // 文字领读：新屏的句子首尾报给宿主（宿主侧没开文字领读时直接丢弃）。
    this.reportTextLeadsScreenCues(false);
  },
  // BUG-2711：拆屏判据（measureScreenFits → renderedTextFitsBounds）认的是**字形墨迹**
  // 落在内容盒内，而 flex 居中认的是段落的 margin 盒。长段落被拆开后，屏上那一截的
  // margin 盒（两侧各 1em 段距 + 末列半行距）比内容盒宽，`max-width: 100%` 把内容钳成
  // 满宽、flex 无从居中，段落只能从 block-start 一侧贴着段距往 block-end 排——竖排右边
  // 空出「边距 + 1em + 半行距」、最左列压进左边距；横排同理上宽下窄。这里用与判据同一
  // 把尺子（墨迹）沿 block 轴把本屏摆正：判据已保证墨迹装得下，平移后不会越出内容盒。
  // 含图片/媒体的屏交回 flex 居中（图片晚加载会改几何，这里算的偏移会过期）；墨迹本身
  // 就比内容盒宽的（不可拆的溢出屏）不动，否则会把屏首也推出裁切区。
  //
  // BUG-2751：平移走**布局**——内容的一侧 margin = d、对侧 = -d——不再挂 transform。
  // iOS WebKit 在竖排（vertical-rl 翻转块方向）文档里给带绘制期偏移（transform /
  // position: relative 都一样）的盒算失效矩形时把偏移镜像了，差出 2×d：切屏移除旧屏
  // 时旧高亮列一侧 2×d 宽的竖条擦不掉（残留蓝条 / 半个字），新屏同侧一条画不出来
  // （列被切半），直到无关重绘才补上。两侧 margin 和为 0：flex 算尺寸用的可用空间
  // 不变，内容盒尺寸与换列完全不变，只是边框盒挪 d（iOS 模拟器真值帧与 transform 版
  // 逐像素一致）。不能改挪整个屏盒：屏溢出视口后竖排根文档会被滚回去抵消平移。
  centerScreenInk: function(content, preferredInkStart) {
    if (!content || !this.screen || !content.style || !document.createRange) return;
    content.style.removeProperty('transform');
    content.style.removeProperty('margin-left');
    content.style.removeProperty('margin-right');
    content.style.removeProperty('margin-top');
    content.style.removeProperty('margin-bottom');
    if (content.querySelector && content.querySelector('img, svg, video, canvas, iframe')) return;
    var vertical = this.isVertical();
    var screenRect = this.screen.getBoundingClientRect();
    var screenStyle = window.getComputedStyle(this.screen);
    var boxStart = vertical
      ? screenRect.left + (parseFloat(screenStyle.paddingLeft) || 0)
      : screenRect.top + (parseFloat(screenStyle.paddingTop) || 0);
    var boxEnd = vertical
      ? screenRect.right - (parseFloat(screenStyle.paddingRight) || 0)
      : screenRect.bottom - (parseFloat(screenStyle.paddingBottom) || 0);
    var ink = this.blockInkSpan(content, vertical);
    var inkStart = ink.start;
    var inkEnd = ink.end;
    if (!(inkEnd > inkStart) || !(boxEnd > boxStart)) return;
    // 与 rectFitsBounds 同一容差（每侧 1px）。
    if (inkEnd - inkStart > boxEnd - boxStart + 2) return;
    var offset = ((boxStart + boxEnd) - (inkStart + inkEnd)) / 2;
    if (Number.isFinite(preferredInkStart) && inkEnd - inkStart <= boxEnd - boxStart) {
      offset = Math.max(boxStart - inkStart,
          Math.min(boxEnd - inkEnd, preferredInkStart - inkStart));
    }
    if (Math.abs(offset) < 1) return;
    content.style.setProperty(vertical ? 'margin-left' : 'margin-top', offset + 'px');
    content.style.setProperty(vertical ? 'margin-right' : 'margin-bottom', (-offset) + 'px');
  },
  // 本屏全部会渲染的文字（含注音）沿 block 轴的墨迹起止。摆正与「注音装不装得下」共用。
  blockInkSpan: function(content, vertical) {
    var inkStart = Infinity;
    var inkEnd = -Infinity;
    var walker = window.fushiSelection.renderedTextWalker(content);
    var range = document.createRange();
    var node;
    while (node = walker.nextNode()) {
      if (!(node.textContent || '').trim()) continue;
      range.selectNodeContents(node);
      var rects = range.getClientRects ? range.getClientRects() : [];
      for (var i = 0; i < rects.length; i++) {
        var rect = rects[i];
        if (!rect || (!rect.width && !rect.height)) continue;
        inkStart = Math.min(inkStart, vertical ? rect.left : rect.top);
        inkEnd = Math.max(inkEnd, vertical ? rect.right : rect.bottom);
      }
    }
    if (range.detach) range.detach();
    return { start: inkStart, end: inkEnd };
  },
  hideCurrentScreenForReveal: function() {
    this.revealSegments = [];
    this.revealCursor = 0;
    this.clearRevealRange();
    var walker = this.createWalker();
    var textNodes = [];
    var node;
    while (node = walker.nextNode()) {
      if (node.textContent) textNodes.push(node);
    }
    if (this.revealByRangeAvailable()) {
      this.prepareRevealRange(textNodes);
    } else {
      for (var i = 0; i < textNodes.length; i++) {
        this.prepareTextNodeForReveal(textNodes[i]);
      }
    }
    if (!this.revealSegments.length) {
      this.clearRevealRange();
      this.revealComplete = true;
      return;
    }
    this.revealComplete = false;
    this.scheduleRevealTick();
  },
  // BUG-3778：逐字显现不能改屏上 DOM。旧做法把每个文本节点切成「已显现文本 + visibility:hidden
  // 的 span」，每个 tick 在两者之间挪字；Blink 对含 ruby 的段落按不同的文本节点切分排出不同的
  // 行盒（与 BUG-3741 同一机制，含注音那列差 6px），显现推进到注音词时整屏居中平移 3px、显现
  // 完成拆掉 span 时又平移回来。所以支持 CSS Highlight 的引擎上，未显现部分登记成一个 live Range
  // （从下一个要显现的字到屏末），用 ::highlight(fushi-vn-unrevealed) 画成透明，DOM 一字不动；
  // 注音（rt）跟着同一 Range 走，基字显现完才露出。查词命中与窄条层经 window.__fushiRevealRange
  // 认出未显现的字（见 reader_selection_scripts.dart）。不支持 CSS Highlight 的旧 WebView 仍切节点。
  // window.__fushiVnRevealRangeMode === false 可强关，供测试跑兜底路径。
  revealByRangeAvailable: function() {
    if (!window.__fushiCssHighlightsSupported || typeof Highlight !== 'function') return false;
    return window.__fushiVnRevealRangeMode !== false;
  },
  prepareRevealRange: function(textNodes) {
    var ua = (window.navigator && window.navigator.userAgent) || '';
    var webKit = ua.indexOf('AppleWebKit/') >= 0 &&
      ua.indexOf('Chrome/') < 0 && ua.indexOf('Chromium/') < 0;
    for (var i = 0; i < textNodes.length; i++) {
      var node = textNodes[i];
      if (typeof window.__fushiEnsureHighlightPaintable === 'function') {
        window.__fushiEnsureHighlightPaintable(node);
      }
      // WebKit 不给直接挂在 <ruby> 下的基字文本画 ::highlight（macOS WKWebView 实测，与 BUG-3323
      // 同类），未显现的基字会提前露出。建屏时（首帧之前，此后不再动）把它就地包进无样式行内
      // 元素：节点身份不变，ruby 本身不移动（BUG-2806）。
      if (webKit && node.parentNode && window.fushiSelection.rubyForNode(node) === node.parentNode) {
        var wrapper = document.createElement('fushi-hl-text');
        node.parentNode.insertBefore(wrapper, node);
        wrapper.appendChild(node);
      }
      var chars = Array.from(node.textContent);
      var offsets = [];
      var cursor = 0;
      for (var c = 0; c < chars.length; c++) {
        offsets.push(cursor);
        cursor += chars[c].length;
      }
      this.revealSegments.push({ node: node, chars: chars, offsets: offsets, revealed: 0 });
    }
    if (!this.revealSegments.length) return;
    var content = this.screen.firstChild;
    var range = document.createRange();
    range.setStart(this.revealSegments[0].node, 0);
    range.setEnd(content, content.childNodes.length);
    window.__fushiRevealRange = range;
    this.paintRevealRange();
  },
  // 只改 live Range 的端点不保证引擎重绘，每次推进都重新登记一份 Highlight。
  paintRevealRange: function() {
    var range = window.__fushiRevealRange;
    if (!range) return;
    var highlight = new Highlight(range);
    // 压过查词 / 当前句等所有高亮的字色。
    highlight.priority = 100;
    CSS.highlights.set('fushi-vn-unrevealed', highlight);
  },
  clearRevealRange: function() {
    if (!window.__fushiRevealRange) return;
    window.__fushiRevealRange = null;
    if (window.CSS && CSS.highlights) CSS.highlights.delete('fushi-vn-unrevealed');
  },
  prepareTextNodeForReveal: function(node) {
    var parent = node.parentNode;
    if (!parent) return;
    var text = node.textContent || '';
    if (!text) return;
    var charOffset = this.rangeMap.cloneTextOffsetForNode(node);
    var rawOffset = this.rangeMap.cloneTextRawOffsetForNode(node);
    var visible = document.createTextNode('');
    var hidden = document.createElement('span');
    hidden.setAttribute('data-fushi-visual-novel-unrevealed', '');
    hidden.setAttribute('aria-hidden', 'true');
    hidden.appendChild(document.createTextNode(text));
    parent.insertBefore(visible, node);
    parent.insertBefore(hidden, node);
    parent.removeChild(node);
    this.rangeMap.registerCloneTextOffset(visible, charOffset, rawOffset);
    this.revealSegments.push({
      visible: visible,
      hidden: hidden,
      hiddenText: hidden.firstChild,
      chars: Array.from(text),
      revealed: 0
    });
  },
  scheduleRevealTick: function() {
    var speed = Number(this.revealSpeed);
    if (!Number.isFinite(speed) || speed <= 0) {
      this.completeCurrentReveal();
      return;
    }
    var delay = Math.max(1, 1000 / speed);
    this.revealTimer = setTimeout(() => this.revealNextCharacter(), delay);
  },
  revealNextCharacter: function() {
    this.revealTimer = null;
    if (this.revealComplete) return;
    if (!this.revealOneCharacter()) {
      this.completeCurrentReveal();
      return;
    }
    if (this.revealCursor >= this.totalRevealCharacters()) {
      this.completeCurrentReveal();
      return;
    }
    this.scheduleRevealTick();
  },
  revealOneCharacter: function() {
    var range = window.__fushiRevealRange;
    for (var i = 0; i < this.revealSegments.length; i++) {
      var segment = this.revealSegments[i];
      if (segment.revealed >= segment.chars.length) continue;
      segment.revealed += 1;
      this.revealCursor += 1;
      if (range) {
        var next = segment.revealed < segment.chars.length ? segment : this.revealSegments[i + 1];
        if (next) {
          range.setStart(next.node, next === segment ? segment.offsets[segment.revealed] : 0);
          this.paintRevealRange();
        }
        return true;
      }
      segment.visible.textContent = segment.chars.slice(0, segment.revealed).join('');
      segment.hiddenText.textContent = segment.chars.slice(segment.revealed).join('');
      return true;
    }
    return false;
  },
  totalRevealCharacters: function() {
    return this.revealSegments.reduce(function(total, segment) {
      return total + segment.chars.length;
    }, 0);
  },
  clearRevealTimer: function() {
    if (this.revealTimer !== null && this.revealTimer !== undefined) {
      clearTimeout(this.revealTimer);
    }
    this.revealTimer = null;
  },
  completeCurrentReveal: function() {
    this.clearRevealTimer();
    this.clearRevealRange();
    this.revealSegments.forEach(function(segment) {
      if (!segment.hidden) return;
      segment.visible.textContent = segment.chars.join('');
      if (segment.hidden.parentNode) {
        segment.hidden.parentNode.removeChild(segment.hidden);
      }
    });
    this.revealSegments = [];
    this.revealCursor = 0;
    this.revealComplete = true;
    this.buildNodeOffsets();
    if (window.__fushiLanes) window.__fushiLanes.repaint();
    this.applyCurrentScreenHighlights();
    this.refreshSentenceAudioCuePresentation();
    this.applyActiveSelectorCue();
  },
  patchHighlightsForVisualNovel: function() {
    var highlights = window.fushiHighlights;
    if (!highlights || highlights.fushiVisualNovelPatched) return;
    var reader = this;
    var originalCreateHighlight = typeof highlights.createHighlight === 'function'
      ? highlights.createHighlight.bind(highlights)
      : null;
    var originalRemoveHighlight = typeof highlights.removeHighlight === 'function'
      ? highlights.removeHighlight.bind(highlights)
      : null;
    highlights.collectSegments = function(offset, length) {
      return reader.highlightSegmentsForChapterRawRange(offset, length);
    };
    if (originalCreateHighlight) {
      highlights.createHighlight = function(color, id) {
        var result = originalCreateHighlight(color, id);
        if (result) reader.rememberCreatedHighlight(id, color, result);
        return result;
      };
    }
    if (originalRemoveHighlight) {
      highlights.removeHighlight = function(id) {
        reader.forgetHighlight(id);
        return originalRemoveHighlight(id);
      };
    }
    highlights.fushiVisualNovelPatched = true;
  },
  highlightSegmentsForChapterRawRange: function(offset, length) {
    return this.rangeMap.collectRawSegments(offset, length);
  },
  rememberCreatedHighlight: function(id, color, result) {
    var highlights = Array.isArray(this.initialHighlights) ? this.initialHighlights.slice() : [];
    highlights = highlights.filter(function(highlight) { return highlight.id !== id; });
    highlights.push({
      id: id,
      color: color,
      offset: result.offset,
      text: result.text
    });
    this.initialHighlights = highlights;
  },
  forgetHighlight: function(id) {
    if (!Array.isArray(this.initialHighlights)) return;
    this.initialHighlights = this.initialHighlights.filter(function(highlight) {
      return highlight.id !== id;
    });
  },
  clearCurrentHighlightWrappers: function() {
    var highlights = window.fushiHighlights;
    if (!highlights || !highlights.wrappers || typeof highlights.wrappers.forEach !== 'function') return;
    var wrapperGroups = [];
    highlights.wrappers.forEach(function(wrappers) {
      wrapperGroups.push(wrappers);
    });
    highlights.wrappers.clear();
    var self = this;
    this.withLiveRangeBatch(function() {
      for (var i = 0; i < wrapperGroups.length; i++) {
        self.unwrap(wrapperGroups[i]);
      }
    });
  },
  applyCurrentScreenHighlights: function() {
    var highlights = Array.isArray(this.initialHighlights) ? this.initialHighlights : [];
    if (!highlights.length || !window.fushiHighlights || typeof window.fushiHighlights.applyHighlights !== 'function') return;
    this.patchHighlightsForVisualNovel();
    this.clearCurrentHighlightWrappers();
    window.fushiHighlights.applyHighlights(highlights);
  },
  paginate: function(direction) {
    if (this.nativeSelectionActive) return "limit";
    if (!this.screens.length) return "limit";
    if (direction === "forward") {
      if (!this.revealComplete) {
        this.completeCurrentReveal();
        return "revealed";
      }
      if (this.currentScreenIndex >= this.screens.length - 1) return "limit";
      this.renderScreen(this.currentScreenIndex + 1, false);
      return "scrolled";
    }
    if (this.currentScreenIndex <= 0) return "limit";
    var previous = this.screens[this.currentScreenIndex - 1];
    this.renderScreen(this.currentScreenIndex - 1, true, () => this.screenIndexForSlice(previous, true));
    return "scrolled";
  },
  calculateProgress: function() {
    if (!this.screens.length) return 0;
    return this.progressForScreen(this.screens[this.currentScreenIndex]);
  },
  // BUG-1241：VN 的末屏可能与末尾字符共享进度锚；完成态以屏索引为准。
  isAtEnd: function() {
    return !!this.screens.length &&
      this.currentScreenIndex >= this.screens.length - 1;
  },
  screenIndexForProgress: function(progress) {
    if (!this.screens.length) return 0;
    var target = Math.min(1, Math.max(0, Number(progress) || 0));
    for (var i = 0; i < this.screens.length; i++) {
      if (this.screenProgressAnchor(this.screens[i]) + 1e-9 >= target) return i;
    }
    return this.screens.length - 1;
  },
  // BUG-2576：宿主的 restoreProgress 口径里 `>= 0.99` 是「章末」的约定值（往前翻到
  // 上一章 `_navigateToChapter(prev, progress: 0.99)`），分页 / 连续 shell 都专门分流到
  // scrollToChapterEnd（reader_pagination_scripts.dart）。VN 此前只按进度锚线性找
  // 「第一个尾锚 >= 0.99 的屏」，屏数一多就停在距末屏还差几屏的地方——用户感知是
  // 「往前翻章落到奇怪的位置」。restore 入口统一走这里；calculateProgress 往返
  // （refit / 样式重锚）仍走 screenIndexForProgress，不受 0.99 阈值影响。
  screenIndexForRestoreProgress: function(progress) {
    if (!this.screens.length) return 0;
    var target = Number(progress) || 0;
    if (target >= 0.99) return this.screens.length - 1;
    return this.screenIndexForProgress(target);
  },
  restoreProgress: async function(progress) {
    await this.ensureReady();
    var locate = () => this.screenIndexForRestoreProgress(progress);
    this.renderScreen(locate(), true, locate);
    this.notifyRestoreComplete();
  },
  screenIndexForFragment: function(fragment) {
    var raw = (fragment || '').trim();
    if (!raw) return -1;
    for (var i = 0; i < this.screens.length; i++) {
      if (this.screenContainsFragment(this.screens[i], raw)) return i;
    }
    return -1;
  },
  jumpToFragment: async function(fragment) {
    await this.ensureReady();
    var locate = () => this.screenIndexForFragment(fragment);
    var index = locate();
    if (index < 0) {
      this.notifyRestoreComplete();
      return false;
    }
    this.renderScreen(index, true, locate);
    this.notifyRestoreComplete();
    return true;
  },
  // 变更判据只看下发的原始数据（id / 提示坐标 / 原文），不看重定位结果：重定位结果由这三者
  // 加源章节唯一决定，而这里比较的是「新数据」与「旧数据」，新数据还没重定位。
  sentenceAudioCueSignature: function(cues) {
    var items = Array.isArray(cues) ? cues : [];
    return JSON.stringify(items.map((cue) => ({
      id: cue && cue.id ? String(cue.id) : '',
      start: Math.max(0, Number(cue && cue.start) || 0),
      length: Math.max(0, Number(cue && cue.length) || 0),
      text: cue && cue.text ? String(cue.text) : ''
    })));
  },
  sentenceAudioCueDataChanged: function(cues) {
    return this.sentenceAudioCueSignature(cues) !== this.sentenceAudioCuesSignature;
  },
  setSentenceAudioCueData: function(cues) {
    this.sentenceAudioCues = Array.isArray(cues) ? cues : [];
    this.sentenceAudioCueMap = new Map();
    for (var i = 0; i < this.sentenceAudioCues.length; i++) {
      var cue = this.sentenceAudioCues[i];
      if (cue && cue.id) this.sentenceAudioCueMap.set(cue.id, cue);
    }
    this.sentenceAudioCueSpans = this.resolveSentenceAudioCueSpans(this.sentenceAudioCues);
    this.sentenceAudioCuesSignature = this.sentenceAudioCueSignature(this.sentenceAudioCues);
  },
  // 与 Dart AudioTextNormalizer / 分页 shell 同口径：剥成可匹配字后值折叠（片假名→平假名等）。
  foldNormalize: function(text) {
    return window.fushiSentenceAudioRelocation.foldText(this.normalizeText(text));
  },
  // 源章节的归一化（已折叠）全文，与 contentStream 的 startMatchable 同一坐标：同一批文本
  // 条目、同一个 isMatchableChar、UTF-16 码元计数（折叠 1:1 码元，长度不变）。
  buildSentenceAudioNormText: function() {
    var entries = this.contentStream ? this.contentStream.textEntries : [];
    var relocation = window.fushiSentenceAudioRelocation;
    var parts = [];
    for (var e = 0; e < entries.length; e++) {
      var text = entries[e].text || '';
      var chunk = '';
      var i = 0;
      while (i < text.length) {
        var cp = text.codePointAt(i);
        var ch = String.fromCodePoint(cp);
        if (this.isMatchableChar(ch)) chunk += String.fromCodePoint(relocation.foldCodePoint(cp));
        i += ch.length;
      }
      parts.push(chunk);
    }
    return parts.join('');
  },
  // 下发的 start / length 只是 Dart 匹配器坐标系里的提示（BUG-060）。与分页 / 连续模式同一套
  // 重定位（window.fushiSentenceAudioRelocation.resolveSpans）：用 cue 原文在**整章**源文本里
  // 就近、单调地找真实位置。VN 的切屏归属、跨屏合并、当前句高亮、中键反查都经
  // sentenceAudioCueStart / sentenceAudioCueEnd 读这里的结果——此前 VN 直接认提示坐标，提示
  // 偏 3 个字整章每句高亮就全错，另两种模式仍对（测量组 m1 gap-readerjs2-8）。
  // 内容流就是整章，文本不随切屏 / 迟到图片重切而变，所以每份 cue 数据只解析一次。
  resolveSentenceAudioCueSpans: function(cues) {
    var spans = new Map();
    if (!Array.isArray(cues) || !cues.length || !this.contentStream) return spans;
    var hints = [];
    for (var i = 0; i < cues.length; i++) {
      var cue = cues[i];
      if (!cue || !cue.id) continue;
      hints.push({
        id: cue.id,
        needle: this.foldNormalize(cue.text || ''),
        hint: Number.isFinite(Number(cue.start)) ? Math.max(0, Number(cue.start)) : null,
        length: Math.max(0, Number(cue.length) || 0)
      });
    }
    var resolved = window.fushiSentenceAudioRelocation.resolveSpans(this.buildSentenceAudioNormText(), hints);
    for (var r = 0; r < resolved.length; r++) {
      spans.set(resolved[r].id, { start: resolved[r].start, len: Math.max(0, resolved[r].len) });
    }
    return spans;
  },
  sentenceAudioCueForInput: function(cue) {
    if (!cue) return null;
    if (typeof cue === 'string') return this.sentenceAudioCueMap.get(cue) || null;
    if (cue.id) {
      this.sentenceAudioCueMap.set(cue.id, cue);
    }
    return cue;
  },
  // 章内归一化坐标：优先取重定位结果，数据里没有这条 cue 时才退回下发的提示坐标。
  sentenceAudioCueSpan: function(cue) {
    var span = cue && cue.id ? this.sentenceAudioCueSpans.get(cue.id) : null;
    if (span) return span;
    return {
      start: Math.max(0, Number(cue && cue.start) || 0),
      len: Math.max(0, Number(cue && cue.length) || 0)
    };
  },
  sentenceAudioCueStart: function(cue) {
    return this.sentenceAudioCueSpan(cue).start;
  },
  sentenceAudioCueEnd: function(cue) {
    var span = this.sentenceAudioCueSpan(cue);
    return span.start + span.len;
  },
  screenMatchableOffset: function(screen, end) {
    if (!this.contentStream) return null;
    var rawOffset = end ? this.screenEndRawCount(screen) : this.screenStartRawCount(screen);
    return this.contentStream.matchableOffsetForRawOffset(rawOffset);
  },
  sentenceAudioCueIntersectsScreen: function(cue, screen) {
    if (!cue || !screen) return false;
    var start = this.sentenceAudioCueStart(cue);
    var end = this.sentenceAudioCueEnd(cue);
    var screenStart = this.screenMatchableOffset(screen, false);
    var screenEnd = this.screenMatchableOffset(screen, true);
    return end > start ? start < screenEnd && end > screenStart
      : start >= screenStart && start <= screenEnd;
  },
  screenIndexForSentenceAudioCue: function(cue) {
    if (!cue || !this.screens || !this.screens.length) return -1;
    var start = this.sentenceAudioCueStart(cue);
    for (var i = 0; i < this.screens.length; i++) {
      var screen = this.screens[i];
      if (start >= this.screenMatchableOffset(screen, false) &&
          start < this.screenMatchableOffset(screen, true)) return i;
    }
    for (var j = 0; j < this.screens.length; j++) {
      if (this.sentenceAudioCueIntersectsScreen(cue, this.screens[j])) return j;
    }
    return -1;
  },
  collectSentenceAudioCueRanges: function(cues) {
    var normalized = [];
    for (var i = 0; i < cues.length; i++) {
      var cue = this.sentenceAudioCueForInput(cues[i]);
      if (!cue || !cue.id) continue;
      var start = this.sentenceAudioCueStart(cue);
      normalized.push({ id: cue.id, start: start, length: this.sentenceAudioCueEnd(cue) - start });
    }
    return this.rangeMap.collectMatchableCueRanges(normalized);
  },
  rememberSentenceAudioCueSources: function(cueRanges) {
    for (var i = 0; i < cueRanges.length; i++) {
      this.cueSourceRanges.set(cueRanges[i].id, cueRanges[i]);
    }
  },
  sentenceAudioInlineTargetsForCue: function(cueId) {
    return this.cueWrappers.get(cueId) || (this.cueRanges && this.cueRanges.get(cueId)) || [];
  },
  wrapSentenceAudioCueRanges: function(cueRanges) {
    var self = this;
    return this.withLiveRangeBatch(function() {
      return self.wrapSentenceAudioCueRangesInBatch(cueRanges);
    });
  },
  wrapSentenceAudioCueRangesInBatch: function(cueRanges) {
    var wrapped = new Map();
    // BUG-3518：WebKit 上切开文本节点会丢掉切口处的字距调整、整行后移；VN 又是播放到那句才包裹，
    // 排版恰好在高亮出现那一刻变动（句子被「顶开」）。那边改登记 Range，不动 DOM。
    // BUG-3741：Blink 同样会变——包裹段落里后一句的文本节点，同段含 ruby 那一列的行盒差出 6px，
    // 整屏居中跟着平移。所以 VN 在任何支持 CSS Highlight 的引擎上都登记 Range；包裹只留给旧 WebView。
    // BUG-3776：Blink 上要换字色时不登记 Range（CSS Highlight 换色会把墨迹裁进字框），改包裹；
    // 包裹在换屏时（显示之前）就做完（prewrapScreenSentenceAudioCues），播放中不再切 DOM。
    var rangeLayer = window.__fushiCueRanges;
    if (rangeLayer && rangeLayer.availableForLiveText() && !this.recolorsSentenceAudioByWrapping()) {
      if (!this.cueRanges) this.cueRanges = new Map();
      for (var r = 0; r < cueRanges.length; r++) {
        var built = rangeLayer.build(cueRanges[r].ranges);
        if (!built.length) continue;
        this.cueRanges.set(cueRanges[r].id, built);
        wrapped.set(cueRanges[r].id, built);
      }
      rangeLayer.track(this.cueRanges);
      return wrapped;
    }
    for (var i = cueRanges.length - 1; i >= 0; i--) {
      var id = cueRanges[i].id;
      var ranges = cueRanges[i].ranges;
      if (!ranges.length) continue;
      // BUG-2917：与分页 / 连续模式同一套分组（sentenceAudioWrapItems）——同一父节点下
      // 相邻的片段整组包进一个 wrapper，ruby 内基字就地单独包、ruby 不移动；逐段各包一个
      // wrapper 时竖排注音处整句高亮断成一截一截。
      // 播放中按句懒包裹（ensureSentenceAudioInlineTargetsForCue），此时可能已有查词选区 / 原生选区：
      // 走共享的 wrapSentenceAudioGroup（切开 / 搬移经 __fushiLiveRanges），不用 extractContents。
      var items = this.sentenceAudioWrapItems(ranges);
      var wrappers = [];
      for (var g = items.length - 1; g >= 0; g--) {
        var wrapper = document.createElement('span');
        wrapper.className = 'fushi-sentence-audio-cue';
        wrappers.push(this.wrapSentenceAudioGroup(items[g], wrapper));
      }
      wrappers.reverse();
      this.cueWrappers.set(id, wrappers);
      wrapped.set(id, wrappers);
    }
    return wrapped;
  },
  recolorsSentenceAudioByWrapping: function() {
    var layer = window.__fushiCueRanges;
    if (!layer || typeof layer.recolorClipsInk !== 'function' || !this.screen) return false;
    return layer.recolorClipsInk(this.screen.querySelector('p') || this.screen);
  },
  // BUG-3776：换字色走包裹时，屏上各句在这一屏显示之前一次包好（BUG-3741：句子已在屏上再切文本
  // 节点，Blink 含 ruby 的段落会重排、整屏平移）。之后播放只切 class。
  prewrapScreenSentenceAudioCues: function() {
    if (!this.sentenceAudioCues.length || !this.recolorsSentenceAudioByWrapping()) return;
    var screen = this.screens && this.screens[this.currentScreenIndex];
    if (!screen) return;
    var self = this;
    var cues = this.sentenceAudioCues.filter(function(cue) {
      return self.sentenceAudioCueIntersectsScreen(self.sentenceAudioCueForInput(cue), screen);
    });
    if (!cues.length) return;
    this.buildNodeOffsets();
    var cueRanges = this.collectSentenceAudioCueRanges(cues);
    this.rememberSentenceAudioCueSources(cueRanges);
    this.prepareSentenceAudioInlineTargets(cueRanges);
  },
  prepareSentenceAudioInlineTargets: function(cueRanges) {
    this.wrapSentenceAudioCueRanges(cueRanges);
    this.buildNodeOffsets();
  },
  ensureSentenceAudioInlineTargetsForCue: function(cueId) {
    if (this.sentenceAudioInlineTargetsForCue(cueId).length) return;
    var cue = this.sentenceAudioCueMap.get(cueId);
    if (!cue) return;
    var cueRanges = this.collectSentenceAudioCueRanges([cue]);
    this.rememberSentenceAudioCueSources(cueRanges);
    this.prepareSentenceAudioInlineTargets(cueRanges);
  },
  clearInlineSentenceAudioCue: function(cueId) {
    if (window.__fushiCueRanges && (!cueId || (this.cueRanges && this.cueRanges.has(cueId)))) {
      window.__fushiCueRanges.hide();
    }
    var clearWrappers = function(wrappers) {
      wrappers.forEach(function(wrapper) {
        wrapper.classList.remove('fushi-sentence-audio-active');
      });
    };
    if (cueId) {
      clearWrappers(this.cueWrappers.get(cueId) || []);
      return;
    }
    this.cueWrappers.forEach(clearWrappers);
  },
  applyInlineSentenceAudioCue: function(cueId) {
    var ranges = this.cueRanges && this.cueRanges.get(cueId);
    if (ranges && ranges.length) {
      window.__fushiCueRanges.show(ranges);
      return true;
    }
    var wrappers = this.cueWrappers.get(cueId) || [];
    wrappers.forEach(function(wrapper) {
      wrapper.classList.add('fushi-sentence-audio-active');
    });
    // 底色由窄条层（__fushiLanes）按 active class 画：同一行里被注音拆开的 wrapper 并成一条，
    // 不再逐缝补 box-shadow（与分页 / 连续模式相同）。
    return wrappers.length > 0;
  },
  clearSentenceAudioCuePresentation: function() {
    this.clearInlineSentenceAudioCue();
  },
  clearCurrentSentenceAudioScreenTargets: function() {
    this.cueSourceRanges.clear();
    this.cueWrappers.clear();
    if (this.cueRanges && this.cueRanges.size) {
      if (window.__fushiCueRanges) window.__fushiCueRanges.hide();
      this.cueRanges.clear();
    }
  },
  clearSentenceAudioTargets: function() {
    this.clearSentenceAudioCuePresentation();
    var self = this;
    this.withLiveRangeBatch(function() {
      self.cueWrappers.forEach(function(wrappers) {
        self.unwrap(wrappers);
      });
    });
    this.cueWrappers.clear();
    if (this.cueRanges) {
      if (window.__fushiCueRanges) window.__fushiCueRanges.untrack(this.cueRanges);
      this.cueRanges.clear();
    }
    this.cueSourceRanges.clear();
    this.buildNodeOffsets();
  },
  applySentenceAudioCues: function(cues) {
    var activeCueId = this.activeCueId;
    var nextCues = Array.isArray(cues) ? cues : [];
    var shouldRebuildScreens = this.mergeCrossScreenSentenceAudioCues && this.sentenceAudioCueDataChanged(nextCues);
    var progress = shouldRebuildScreens ? this.calculateProgress() : null;
    this.clearSentenceAudioTargets();
    this.setSentenceAudioCueData(nextCues);
    this.activeCueId = activeCueId && this.sentenceAudioCueMap.has(activeCueId) ? activeCueId : null;
    if (shouldRebuildScreens) {
      this.buildScreens();
      var locate = () => this.screenIndexForProgress(progress);
      this.renderScreen(locate(), true, locate);
      return;
    }
    this.buildNodeOffsets();
    this.prewrapScreenSentenceAudioCues();
    if (this.activeCueId) this.refreshSentenceAudioCuePresentation();
    // 句子数据晚于首屏渲染到达：补报一次当前屏范围（文字领读）。
    this.reportTextLeadsScreenCues(false);
  },
  highlightSentenceAudioCue: function(cue, reveal, pauseEnabled, fromChapterStart) {
    var cueObject = this.sentenceAudioCueForInput(cue);
    var cueId = typeof cue === 'string' ? cue : cueObject && cueObject.id;
    if (!cueId) return null;
    this.clearSentenceAudioCuePresentation();
    this.activeCueId = cueId;
    if (!cueObject) {
      this.refreshSentenceAudioCuePresentation();
      return null;
    }
    var locate = () => this.screenIndexForSentenceAudioCue(cueObject);
    var targetIndex = locate();
    if (targetIndex < 0) {
      this.refreshSentenceAudioCuePresentation();
      return null;
    }
    if (reveal && this.pauseAtCrossedMediaScreen(targetIndex, pauseEnabled, fromChapterStart)) {
      return this.calculateProgress();
    }
    if (targetIndex !== this.currentScreenIndex) {
      if (!reveal) {
        this.refreshSentenceAudioCuePresentation();
        return null;
      }
      this.renderScreen(targetIndex, true, locate);
      this.refreshSentenceAudioCuePresentation();
      return this.calculateProgress();
    }
    if (!this.revealComplete) this.completeCurrentReveal();
    this.refreshSentenceAudioCuePresentation();
    return null;
  },
  clearSentenceAudioCue: function() {
    this.clearSentenceAudioCuePresentation();
    this.activeCueId = null;
    this.activeSelectorCue = null;
    this.applyActiveSelectorCue();
  },
  refreshSentenceAudioCuePresentation: function() {
    if (!this.activeCueId) return;
    this.clearInlineSentenceAudioCue(this.activeCueId);
    var cue = this.sentenceAudioCueMap.get(this.activeCueId);
    var screen = this.screens && this.screens[this.currentScreenIndex];
    if (!cue || !this.sentenceAudioCueIntersectsScreen(cue, screen) || !this.revealComplete) return;
    this.ensureSentenceAudioInlineTargetsForCue(this.activeCueId);
    this.applyInlineSentenceAudioCue(this.activeCueId);
  },
  resetSentenceAudioCues: function() {
    this.clearSentenceAudioTargets();
    this.setSentenceAudioCueData([]);
    this.activeCueId = null;
    this.activeSelectorCue = null;
    this.applyActiveSelectorCue();
  },
  // BUG-3328：拆包裹与合并文本节点都经 __fushiLiveRanges（定义在选区脚本），查词选区的
  // 「节点 + 偏移」与 live Range 换算到合并后的节点，不随被并掉的节点一起失效。
  unwrap: function(wrappers) {
    var guard = window.__fushiLiveRanges;
    var parents = [];
    wrappers.forEach(function(wrapper) {
      var parent = guard.unwrap(wrapper);
      if (parent && parents.indexOf(parent) < 0) parents.push(parent);
    });
    parents.forEach(function(parent) { guard.normalize(parent); });
    this.buildNodeOffsets();
  }
}, {
  // ── VN 对宿主契约（R.INTERFACE）的实现 ───────────────────────────────────────
  // hoshi a 的 VN 对象（上面的字面量）没有这些方法；Fushi 的宿主会调它们，所以 VN 在这里
  // 直接实现。以前是 21 处 `if (typeof vn.X !== 'function')` 事后补接口，缺一个就静默；
  // 现在一律直接定义（组合的最后一段，同名覆盖前面的实现），齐不齐由 core 在 boot 前对
  // R.INTERFACE 逐项核对。
  //
  // 输入策略：横滑 / 鼠标拖动 / 滚轮都推进屏（与分页同一条 paginate 契约，BUG-2364）；
  // 点空白按「点击前进」开关交给 Dart 判推进还是唤栏（TODO-909 / BUG-1195）。
  swipeTurnsPage: function() { return true; },
  blankTapAdvances: function() { return vnClickAdvance; },
  // document 里只有当前一屏的克隆（已渲染出屏后）：节点的章内位置只认 buildNodeOffsets
  // 建的映射表。
  documentIsScreenClone: function() { return !!this.rangeMap; },
  // 章级学习单位总数：document 里只有当前一屏的克隆，按整章源文本在 initialize 时算好的
  // totalChapterChars 回答（还没算好时 0，宿主在 document 上现数）。
  chapterCharTotal: function() {
    return this.totalChapterChars > 0 ? this.totalChapterChars : 0;
  },
  // VN 一次只渲染一屏克隆，没有「在整章 document 里滚到某处」这回事：节点揭示交还宿主
  // （false = 宿主自己 scrollIntoView）；有声书 cue 的揭示走 highlightSelectorCue /
  // highlightSentenceAudioCue 的换屏，不走 revealAudioCue（返回 false = 没有揭示）。
  revealNode: function() { return false; },
  revealAudioCue: function() { return false; },
  audioCueSpan: function() { return null; },
  // 迟到的图片由 VN 自己的重切屏处理（scheduleLateImageRelayout），没有迟到图片锚。
  reapplyImageLateAnchor: function() { return false; },
  // 没有迟到图片锚 / 恢复锚可放弃：用户滚动意图是空操作。
  noteUserScroll: function() {},
  // BUG-1688：可用盒变了（视口尺寸 or chrome 预留带）就得按新盒重切屏并停在原处。
  // updatePageSize / setChromeInsets 只在「写哪几个 CSS 变量」上不同，重切动作同一份。
  // 可选 anchorCharOffset（BUG-2261 样式重锚用）：给了就落到覆盖该字符偏移的屏，
  // 查无 / 没给才退回按重切前的进度比例选屏。
  //
  // heldCharOffset（可用盒变了时）：内容没变的屏照样原地保留，变了才落到覆盖它的屏。
  //
  // 没给 anchorCharOffset 的重切（可用盒变了 / 迟到的图片）不改 CSS、不改正文：重切后
  // 当前屏如果还是同一片内容（screenSliceKey 相同），屏上的 DOM 就是对的，原地保留——
  // renderScreen 会清选区、清逐字显现并把整屏直接补完，工具栏一开一关就打断正在显现的
  // 首屏、关掉查词选区。只有当前屏的内容真的变了才重渲。样式重锚（给了偏移）照旧重渲。
  // rebuildBaseScreens = true（迟到的图片改了归类）：连 baseScreens 一起按现状重建，
  // 查不到同一片内容时按重切前当前屏的首字符偏移落回。
  screenSliceKey: function(screen) {
    if (!screen) return '';
    return [
      this.screenStartRawCount(screen),
      this.screenEndRawCount(screen),
      this.screenStartCharCount(screen),
      this.screenEndCharCount(screen),
      screen.standalone ? 1 : 0,
      screen.splittable ? 1 : 0,
      screen.mediaStop ? 1 : 0,
      screen.order === undefined ? '' : screen.order,
      screen.preorder === undefined ? '' : screen.preorder
    ].join('|');
  },
  // 新屏表里与 before 同一片内容的屏；查无或有歧义（多屏同 key，例如没有顺序号的零宽屏）
  // 返回 -1，调用方照旧重渲。
  screenIndexOfSameSlice: function(before) {
    if (!before || !this.screens) return -1;
    var key = this.screenSliceKey(before);
    var found = -1;
    for (var i = 0; i < this.screens.length; i++) {
      if (this.screenSliceKey(this.screens[i]) !== key) continue;
      if (found >= 0) return -1;
      found = i;
    }
    return found;
  },
  // 屏上内容不动，只认领新下标并补做随可用盒变化的几何（溢出滚动、墨迹居中、窄条层）。
  keepCurrentScreenAt: function(index, preferredInkStart) {
    this.currentScreenIndex = index;
    var content = this.screen ? this.screen.firstElementChild : null;
    this._updateScreenScrollable(this.screens && this.screens[index], content);
    this.centerScreenInk(content, preferredInkStart);
    if (window.__fushiLanes) window.__fushiLanes.repaint();
    this.reportTextLeadsScreenCues(false);
  },
  // 按当前屏盒从未拆的屏重新拆一遍。
  refitScreens: function() {
    this.screens = this.fitScreensToViewport(this.baseScreens
      ? this.mergeSentenceAudioCrossScreenScreens(this.baseScreens)
      : this.screens);
    this.assignScreenProgressAnchors();
  },
  // 换排版时的阅读锚：当前屏的首字符，直到用户换到别的屏为止（screen = 上次落定的那一屏，
  // 不是它就说明换过了）。按进度比例选屏在这里不成立——VN 的进度是屏尾，屏一变窄就会落到原屏
  // 的最后一截，跳过前半；逐次重采首字符则每轮退一点。
  _geometryHold: null,
  _currentScreenRecord: function() {
    return (this.screens && this.screens[this.currentScreenIndex]) || null;
  },
  _holdGeometryAnchor: function() {
    var screen = this._currentScreenRecord();
    if (!screen) return null;
    if (!this._geometryHold || this._geometryHold.screen !== screen) {
      this._geometryHold = {
        charOffset: this.screenStartCharCount(screen), screen: screen, reflowed: false
      };
    }
    return this._geometryHold;
  },
  heldReadingAnchorCharOffset: function() {
    var hold = this._geometryHold;
    return hold && hold.reflowed && hold.screen === this._currentScreenRecord()
      ? hold.charOffset : -1;
  },
  _refitForGeometry: function(preserveDockedPosition) {
    this._refitInnerSize = window.innerWidth + 'x' + window.innerHeight;
    var hold = this._holdGeometryAnchor();
    if (!hold) return;
    var content = this.screen && this.screen.firstElementChild;
    if (!preserveDockedPosition) hold.dockInkStart = undefined;
    this.refitScreensToCurrentViewport(undefined, false, hold.charOffset, hold.dockInkStart);
    if (!this.screen || content !== this.screen.firstElementChild) hold.dockInkStart = undefined;
    hold.screen = this._currentScreenRecord();
    hold.reflowed = true;
  },
  // 屏盒跟着原生视口走（100vw / 100vh），宿主报尺寸时 WebView 可能还没变到位，那次切屏用的是
  // 旧盒。等视口真的到了宿主报过的尺寸再切一次；拖窗口途中两者对不上，不逐帧重切。
  _onNativeViewportResized: function() {
    if (!this._currentScreenRecord()) return;
    var style = document.documentElement.style;
    var width = parseFloat(style.getPropertyValue('--page-width'));
    var height = parseFloat(style.getPropertyValue('--reader-viewport-height'));
    if (!(Math.abs(window.innerWidth - width) <= 1) ||
        !(Math.abs(window.innerHeight - height) <= 1)) return;
    if (this._refitInnerSize === window.innerWidth + 'x' + window.innerHeight) return;
    this._refitForGeometry();
  },
  // 宿主要改正文区尺寸（侧板让位）：VN 没有会被重排带走的滚动位，采锚即可，不用挡回传。
  beginViewportResize: function() {
    var hold = this._holdGeometryAnchor();
    return hold ? hold.charOffset : -1;
  },
  endViewportResize: function() {},
  refitScreensToCurrentViewport: function(anchorCharOffset, rebuildBaseScreens, heldCharOffset, preferredInkStart) {
    if (!this.screens || !this.screens.length) return;
    var before = this.screens[this.currentScreenIndex];
    var progress = this.calculateProgress();
    this.applyImageMaxVars();
    if (rebuildBaseScreens) {
      // 拆屏用的逐字表按「哪些块是原子块」过滤，归类变了要一起重建。
      this.viewportFitTextItems = null;
      this.buildScreens();
    } else {
      this.refitScreens();
    }
    var anchor = anchorCharOffset;
    if (anchor === undefined) {
      var same = this.screenIndexOfSameSlice(before);
      if (same >= 0 && this.confirmScreenFits(same, this.screen && this.screen.firstElementChild)) {
        this.keepCurrentScreenAt(same, preferredInkStart);
        return;
      }
      if (rebuildBaseScreens) anchor = this.screenStartCharCount(before);
      else if (heldCharOffset !== undefined) anchor = heldCharOffset;
    }
    var locate = () => {
      var index = this.screenIndexForCharOffset(anchor === undefined ? -1 : anchor);
      return index < 0 ? this.screenIndexForProgress(progress) : index;
    };
    this.renderScreen(locate(), true, locate);
  },
  // BUG-2261：样式实时下发的两阶段重锚入口（与分页/连续 shell 同名同契约：begin 同步
  // 换 CSS + 采锚、返回字符偏移或 -1；commit 在 Dart postFrame settle 后落位）。VN 曾整体
  // 缺席这对方法 → Dart 侧 gate 开时把换 CSS 全托付给它，结果 CSS 一次都没换，字号/
  // 边距/主题等纯 CSS 设置在 VN 下退出重进才生效。VN 没有滚动轴，「落位」= 按新 CSS
  // 重切屏后翻到原来那一屏的字符偏移；没有 _reanchorPending 旗要置（VN 不回传 scroll）。
  beginStyleReanchor: function(styleEl, css) {
    // 正持着锚（侧板开着改字号）就沿用，理由同分页 shell。
    if (this._geometryHold) this._geometryHold.dockInkStart = undefined;
    var held = this.heldReadingAnchorCharOffset();
    var charOffset = held >= 0 ? held : this.getFirstVisibleCharOffset();
    if (styleEl) styleEl.textContent = css;
    if (this.paginationMetrics !== undefined) this.paginationMetrics = null;
    if (!(charOffset >= 0)) return -1;
    this._styleReanchorOffset = charOffset;
    this._styleReanchorHeld = held >= 0 ? this._geometryHold : null;
    return charOffset;
  },
  commitStyleReanchor: function() {
    var off = this._styleReanchorOffset;
    this._styleReanchorOffset = undefined;
    if (!(off >= 0)) return false;
    this.refitScreensToCurrentViewport(off);
    if (this._styleReanchorHeld) {
      this._styleReanchorHeld.screen = this._currentScreenRecord();
      this._styleReanchorHeld = null;
    }
    return true;
  },
  // 四边 inset 可省；为什么与宽高一次下发见分页 shell（这里分两次就是整章切两遍屏）。
  updatePageSize: function(width, height, topPx, bottomPx, leftPx, rightPx) {
    // BUG-1688：原实现整个忽略入参，`--page-width/--page-height` 于是永远是 VN
    // 从没写过的空值，量尺只能退回 100vw/100vh。这里与分页 shell 的 updatePageSize
    // 写同一组变量（含 `--reader-viewport-height`），再按新盒重切屏。
    var w = Math.round(Number(width) || 0);
    var h = Math.round(Number(height) || 0);
    if (topPx !== undefined) {
      window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);
    }
    window.__fushiReaderGeometry.pageBox(w, h, h);
    if (window.__fushiApplyReaderMargins) {
      window.__fushiApplyReaderMargins(w, h);
    }
    this._refitForGeometry();
  },
  getFirstVisibleCharOffset: function() {
    var screen = this.screens && this.screens[this.currentScreenIndex];
    return screen ? this.screenStartCharCount(screen) : -1;
  },
  // 当前屏可见字符区间终点（半开 end）。VN 的 progress 口径本就是屏尾，start / end 都
  // 直接取屏表（screenStartCharCount / screenEndCharCount），不做几何探测。
  getLastVisibleCharOffset: function() {
    var screen = this.screens && this.screens[this.currentScreenIndex];
    return screen ? this.screenEndCharCount(screen) : -1;
  },
  setChromeInsets: function(topPx, bottomPx, leftPx, rightPx, preserveDockedPosition) {
    // BUG-1688：这里原来是 `return null` 的空壳，于是 Dart 侧
    // `_applyChromeInsets`（chrome.part.dart）每次下发的顶栏/底栏预留在 VN 下全部
    // 丢掉，`.fushi-vn-stage` 的 `var(--chrome-*-inset, 0px)` 恒取兜底 0px。
    // 与分页/连续 shell 的 setChromeInsets 写同一组变量，再按新的可用盒重切屏
    // （预留带变化会改变每屏能装多少行，只改 padding 不重切会留下溢出的旧屏）。
    //
    // 下发值与已生效的内联值逐值相同时可用盒没变，直接返回（与分页 / 连续 shell 的
    // _chromeInsetsUnchanged 同一判据）：悬浮底栏下预留恒为 0，开关工具栏前后数值相同，
    // 此前每次都把整章每个可拆屏重量一遍。applyViewportVars 在初始化时写的是同一组内联
    // 变量，所以首次内容就绪的补发也在这里短路。
    if (window.__fushiReaderGeometry.chromeInsetsAre(topPx, bottomPx, leftPx, rightPx)) return null;
    if (preserveDockedPosition) {
      var hold = this._holdGeometryAnchor();
      var content = this.screen && this.screen.firstElementChild;
      if (hold && content && hold.dockInkStart === undefined &&
          !content.querySelector('img, svg, video, canvas, iframe')) {
        var ink = this.blockInkSpan(content, this.isVertical());
        if (ink.end > ink.start) hold.dockInkStart = ink.start;
      }
    }
    window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);
    this._refitForGeometry(preserveDockedPosition);
    return null;
  },
  // BUG-1742：VN 在 detachChapterSource 里把整章正文搬进一个**游离**的 div
  // (this.sourceRoot)，document.body 里从此只剩当前一屏的克隆。任何靠
  // document.querySelector 找正文元素的宿主路径在 VN 下都必然落空——这正是
  // 「非 sasayaki 书的有声书自动跟随失效」的根。正文根必须从这里取。
  contentRoot: function() {
    return this.sourceRoot || document.body;
  },
  // 文字领读（Dart text_leads_page_stop.dart）：每次换屏把当前屏的有声书句子首尾报给
  // 宿主，宿主据此在本屏末句句末停播、翻屏后从新屏首句续播。句子按「句首落在本屏」
  // 归属（跨屏长句归它开头那一屏）；本屏一个句首都没有（整屏都在一句长句中间）时
  // 退回「与本屏相交」。载荷与 cueIdAtPoint 同一身份约定：Sasayaki cue 报
  // `{type:'frag'}`（id = textFragmentId），SRT/VTT/LRC 合成书的 `[data-cue-id]` 报
  // `{type:'sid'}`（id = sentenceIndex）；插图屏 / 无句子报 `{type:'none'}`。
  // 同一屏同一范围不重复报（force 除外：宿主刚打开文字领读 / 恢复落定时要一份当前
  // 值）。adopt = 宿主只登记范围、不当成用户翻屏（文字领读刚生效的那次补报）。
  textLeadsScreenCues: function() {
    var index = this.currentScreenIndex;
    var screen = this.screens && this.screens[index];
    if (!screen) return { type: 'none' };
    var cues = this.sentenceAudioCues;
    if (cues && cues.length) {
      var screenStart = this.screenMatchableOffset(screen, false);
      var screenEnd = this.screenMatchableOffset(screen, true);
      var first = null, last = null, anyFirst = null, anyLast = null;
      for (var i = 0; i < cues.length; i++) {
        var cue = this.sentenceAudioCueForInput(cues[i]);
        if (!cue || !cue.id) continue;
        if (!this.sentenceAudioCueIntersectsScreen(cue, screen)) continue;
        var start = this.sentenceAudioCueStart(cue);
        if (!anyFirst || start < this.sentenceAudioCueStart(anyFirst)) anyFirst = cue;
        if (!anyLast || start > this.sentenceAudioCueStart(anyLast)) anyLast = cue;
        if (screenStart === null || screenEnd === null) continue;
        if (start < screenStart || start >= screenEnd) continue;
        if (!first || start < this.sentenceAudioCueStart(first)) first = cue;
        if (!last || start > this.sentenceAudioCueStart(last)) last = cue;
      }
      if (!first) { first = anyFirst; last = anyLast; }
      if (!first || !last) return { type: 'none' };
      return { type: 'frag', first: first.id, last: last.id };
    }
    var scope = this.screen;
    var root = this.contentRoot();
    var stream = this.contentStream;
    if (!scope || !scope.querySelectorAll) return { type: 'none' };
    var seen = {};
    var ids = [];
    Array.prototype.forEach.call(scope.querySelectorAll('[data-cue-id]'), function(el) {
      var id = el.getAttribute('data-cue-id');
      if (id === null || seen[id]) return;
      seen[id] = true;
      ids.push(id);
    });
    if (!ids.length) return { type: 'none' };
    var starting = [];
    if (root && root.querySelector && stream && typeof stream.sourcePositionForNode === 'function') {
      for (var j = 0; j < ids.length; j++) {
        var node = null;
        try {
          var escaped = (window.CSS && CSS.escape) ? CSS.escape(String(ids[j])) : String(ids[j]);
          node = root.querySelector('[data-cue-id="' + escaped + '"]');
        } catch (_ignored) {}
        var position = node ? stream.sourcePositionForNode(node) : null;
        if (position && this.screenIndexForCharOffset(position.startChar) === index) {
          starting.push(ids[j]);
        }
      }
    }
    var picked = starting.length ? starting : ids;
    return { type: 'sid', first: picked[0], last: picked[picked.length - 1] };
  },
  reportTextLeadsScreenCues: function(force, adopt) {
    if (!window.fushiBridge.available()) return;
    var payload;
    try {
      payload = JSON.stringify(this.textLeadsScreenCues());
    } catch (_ignored) {
      payload = JSON.stringify({ type: 'none' });
    }
    var key = this.currentScreenIndex + '|' + payload;
    if (!force && key === this.lastTextLeadsReportKey) return;
    this.lastTextLeadsReportKey = key;
    window.fushiBridge.emit('onTextLeadsScreenCues', payload, adopt ? 'adopt' : 'change');
  },
  // 中键「跳到点击句」反查（Dart `_seekToClickedSentence` 调 cueIdAtPoint，查词载荷的
  // audioCuePayload 调 cueIdAtDomPoint）。分页 / 连续 shell 按 cue↔DOM 映射表反查，VN 屏上
  // 是克隆、映射表只在播放到某句时才对那一句建——此前 VN 整个缺这对方法，中键恒拿到 null、
  // 静默无反应。VN 的 cue 是章内音频坐标区间（重定位后的 start/len，与跟随同一口径），这里把
  // 点击处换算到同一坐标（getMatchableOffset，克隆 / 源节点都认）再按区间找所属句，
  // 回 `{type:'frag', id}`（id 即 textFragmentId，见 AudiobookBridge）。点在注音上按所属
  // ruby 的基字起点算。
  cueIdAtPoint: function(x, y) {
    // 合成书（SRT / VTT / LRC）的句子不进 sentenceAudioCues，身份在屏上克隆保留的
    // [data-cue-id] 上（与共享段 cueIdAtPoint 同一顺序：先认它，再按章内坐标找）。
    var hit = document.elementFromPoint(x, y);
    var sidEl = hit && hit.closest ? hit.closest('[data-cue-id]') : null;
    if (sidEl) {
      var sid = sidEl.getAttribute('data-cue-id');
      if (sid !== null) return JSON.stringify({ type: 'sid', id: sid });
    }
    if (!window.fushiSelection || !window.fushiSelection.getCaretRange) return null;
    var caret = window.fushiSelection.getCaretRange(x, y);
    if (!caret) return null;
    return this.cueIdAtDomPoint(caret.startContainer, caret.startOffset);
  },
  cueIdAtDomPoint: function(node, off) {
    if (!node) return null;
    var el = node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    var sidEl = el && el.closest ? el.closest('[data-cue-id]') : null;
    if (sidEl) return JSON.stringify({ type: 'sid', id: sidEl.getAttribute('data-cue-id') });
    var cues = this.sentenceAudioCues;
    if (!cues || !cues.length) return null;
    var annotation = el && this.isFurigana(el)
      ? el.closest(window.fushiSelection.rubyAnnotationSelector) : null;
    if (annotation) {
      var ruby = window.fushiSelection.rubyForNode(annotation);
      node = ruby ? this.createWalker(ruby).nextNode() : null;
      off = 0;
    }
    if (!node || node.nodeType !== Node.TEXT_NODE) return null;
    var offset = this.getMatchableOffset(node, off);
    if (offset === null) return null;
    for (var i = 0; i < cues.length; i++) {
      var cue = cues[i];
      if (!cue || !cue.id) continue;
      if (offset >= this.sentenceAudioCueStart(cue) && offset < this.sentenceAudioCueEnd(cue)) {
        return JSON.stringify({ type: 'frag', id: cue.id });
      }
    }
    return null;
  },
  // 章内字符偏移 → 屏索引：**唯一**一份两段式查找（先找覆盖该偏移的屏，再取第一个
  // 末尾越过它的屏，覆盖偏移落在屏间空白 / 媒体单元的情况）。跟随
  // （highlightSelectorCue）、搜索（scrollToSearchMatch）、恢复（restoreToCharOffset）
  // 三条路都调它——restoreToCharOffset 里那份内联双循环已经删掉，不是「提取后留着
  // 原拷贝」：那正是两份实现开始分叉的方式（本注释此前就说了提取、代码却没删）。
  //
  // 查无返回 -1。「查无之后该怎么办」按调用方分：恢复要兜底到进度比例最近的一屏，
  // 跟随 / 搜索则必须什么都不做（乱翻屏比不翻更糟），所以兜底不在本 helper 里。
  screenIndexForCharOffset: function(charOffset) {
    var target = Number(charOffset);
    if (!Number.isFinite(target) || target < 0) return -1;
    if (!this.screens || !this.screens.length) return -1;
    for (var i = 0; i < this.screens.length; i++) {
      if (this.screenContainsCharOffset(this.screens[i], target)) return i;
    }
    for (var j = 0; j < this.screens.length; j++) {
      if (this.screenEndCharCount(this.screens[j]) >= target) return j;
    }
    return -1;
  },
  // BUG-1742：非 sasayaki 书（SRT/VTT/LRC 合成书）的 cue 是纯 CSS 选择器
  // `[data-cue-id="N"]`，宿主原本用 __fushiHighlight → document.querySelector
  // 找它。在 VN 下目标多半根本不在 document 里，querySelector 返回 null 后那条
  // 路径静默早退，跟随永远不翻屏。
  //
  // VN 的「跟随」语义本来就不是滚动而是翻屏，所以这里与 sasayaki 的
  // highlightSentenceAudioCue 收敛到同一条链路：选择器 → 源节点 → 字符偏移 →
  // 屏索引 → renderScreen。
  // async + await ensureReady()：与 restoreToCharOffset / restoreProgress /
  // jumpToFragment 同款。章节加载期到达的 cue 此前因为 this.screens 还是空的而被
  // screenIndexForCharOffset 判成 -1、静默丢弃——正是 BUG-1742 本身的形状。
  // 宿主（audiobook_bridge.dart）是 fire-and-forget 的 evaluateJavascript，不消费
  // 返回值，改成 Promise 对调用方零影响。
  applyActiveSelectorCue: function() {
    try {
      var scope = this.screen;
      if (!scope || !scope.querySelectorAll) return;
      Array.prototype.forEach.call(
        scope.querySelectorAll('.fushi-active'),
        function(el) { el.classList.remove('fushi-active'); }
      );
      if (!this.activeSelectorCue || !this.revealComplete) return;
      var clone = scope.querySelector(this.activeSelectorCue);
      if (clone && clone.classList) clone.classList.add('fushi-active');
    } catch (_ignored) {}
  },
  highlightSelectorCue: async function(selector, reveal, pauseEnabled, fromChapterStart) {
    if (!selector) {
      this.activeSelectorCue = null;
      this.applyActiveSelectorCue();
      return null;
    }
    await this.ensureReady();
    var root = this.contentRoot();
    var node = (root && root.querySelector) ? root.querySelector(selector) : null;
    if (!node) return null;
    var stream = this.contentStream;
    if (!stream || typeof stream.sourcePositionForNode !== 'function') return null;
    var position = stream.sourcePositionForNode(node);
    var locate = () => this.screenIndexForCharOffset(position ? position.startChar : -1);
    var index = locate();
    if (index < 0) return null;
    this.activeSelectorCue = selector;
    if (reveal && this.pauseAtCrossedMediaScreen(index, pauseEnabled, fromChapterStart)) {
      return this.calculateProgress();
    }
    if (index !== this.currentScreenIndex) {
      // reveal=false 是「别打断用户当前阅读位置」的显式请求，不许翻屏。
      if (!reveal) return null;
      this.renderScreen(index, true, locate);
      this.applyActiveSelectorCue();
      return this.calculateProgress();
    }
    if (reveal && !this.revealComplete) this.completeCurrentReveal();
    this.applyActiveSelectorCue();
    return null;
  },
  // BUG-1743：VN 此前完全没有 scrollToSearchMatch，而宿主是裸调
  // `window.fushiReader.scrollToSearchMatch(...)`——VN 下必抛 TypeError，表现为
  // 「搜索结果点了没反应」/「跨章只跳到目标章第一屏」。
  //
  // 不能沿用分页版实现：那一版用 createWalker() 只走当前屏，且靠 scrollToRange
  // 滚动，两个前提在 VN 下都不成立。VN 版在整章的 contentStream 上匹配，再走
  // 与 restoreToCharOffset 同款的「字符偏移 → 屏」链路翻屏。
  scrollToSearchMatch: function(query, hintOffset) {
    if (!query) return null;
    var stream = this.contentStream;
    if (!stream || !stream.textEntries || !stream.textEntries.length) return null;
    var entries = stream.textEntries;
    var segments = [];
    var full = '';
    for (var i = 0; i < entries.length; i++) {
      var text = String(entries[i].text || '');
      segments.push({ entry: entries[i], start: full.length, text: text });
      full += text;
    }
    var lowerQuery = String(query).toLowerCase();
    var lowerFull = full.toLowerCase();
    var matches = [];
    var searchFrom = 0;
    while (searchFrom <= lowerFull.length) {
      var idx = lowerFull.indexOf(lowerQuery, searchFrom);
      if (idx < 0) break;
      matches.push(idx);
      searchFrom = idx + 1;
    }
    if (!matches.length) return null;
    // 就近策略与分页版一致：同章多处命中时取离 hintOffset 最近的一处。
    var hint = Number(hintOffset);
    if (!Number.isFinite(hint)) hint = 0;
    var best = matches[0];
    var bestDist = Math.abs(best - hint);
    for (var m = 1; m < matches.length; m++) {
      var dist = Math.abs(matches[m] - hint);
      if (dist < bestDist) { best = matches[m]; bestDist = dist; }
    }
    var seg = null;
    for (var s = 0; s < segments.length; s++) {
      if (best < segments[s].start + segments[s].text.length) { seg = segments[s]; break; }
    }
    if (!seg) seg = segments[segments.length - 1];
    // 命中下标是「拼接后的原始文本」坐标，而屏索引吃的是**可匹配字符**坐标
    // （countChars 会跳过空白/不可匹配字符）。直接拿 best 当 charOffset 用会
    // 在任何含空白的章节上系统性偏移，必须经命中所在 entry 的前缀换算。
    var localRaw = Math.max(0, best - seg.start);
    var prefix = seg.text.slice(0, localRaw);
    var countChars = (typeof stream.countChars === 'function')
      ? stream.countChars.bind(stream)
      : function(t) { return String(t || '').length; };
    var charOffset = seg.entry.startChar + countChars(prefix);
    var locate = () => this.screenIndexForCharOffset(charOffset);
    var index = locate();
    if (index < 0) return null;
    if (index !== this.currentScreenIndex) {
      this.renderScreen(index, true, locate);
    } else if (!this.revealComplete) {
      // 停在当前屏时也得先把这一屏渲完，否则命中词还没被打字机揭开，屏内
      // 文本节点里根本没有它 → 高亮建不出来。
      this.completeCurrentReveal();
    }
    this.highlightSearchMatchOnScreen(query);
    return this.calculateProgress();
  },
  // BUG-1743 ②：翻到屏之后还得给出**视觉命中标记**。分页版一直有
  // （`CSS.highlights.set('fushi-search', …)`，reader_pagination_scripts.dart），
  // VN 版此前只有下面 clearSearchHighlight 的「删」、没有「建」——那把删除是死代码，
  // 用户翻到屏之后仍要自己在满屏文字里找那个词。
  //
  // 不能拿源流节点建 Range：VN 的整章正文在**游离**的 sourceRoot 里（BUG-1742），
  // ::highlight 只对 document 内的 Range 生效。所以在**当前屏的克隆**上重新定位一次
  // ——命中就在这一屏（否则不会翻到这里），按屏内文本节点的拼接坐标建 Range。
  // 命中横跨屏边界时屏内找不到完整串，如实返回 false 不建高亮（翻屏本身仍然生效）。
  highlightSearchMatchOnScreen: function(query) {
    if (!window.__fushiCssHighlightsSupported) return false;
    var scope = this.screen;
    var needle = String(query || '');
    if (!scope || !needle) return false;
    try {
      // 与 contentStream 同口径（[createWalker]）：屏内克隆照常保留 rt，不过滤就会把注音拼进
      // 命中串（「東<rt>とう</rt>京」拼成「東とう京」，搜「東京」找不到）。
      var walker = this.createWalker(scope);
      var segments = [];
      var full = '';
      var node;
      while ((node = walker.nextNode())) {
        var text = String(node.textContent || '');
        if (!text) continue;
        segments.push({ node: node, start: full.length, length: text.length });
        full += text;
      }
      var from = full.toLowerCase().indexOf(needle.toLowerCase());
      if (from < 0) return false;
      var to = from + needle.length;
      var startNode = null, startOffset = 0, endNode = null, endOffset = 0;
      for (var i = 0; i < segments.length; i++) {
        var seg = segments[i];
        var segEnd = seg.start + seg.length;
        if (!startNode && from < segEnd) {
          startNode = seg.node;
          startOffset = from - seg.start;
        }
        if (startNode && to <= segEnd) {
          endNode = seg.node;
          endOffset = to - seg.start;
          break;
        }
      }
      if (!startNode || !endNode) return false;
      // BUG-3323: make every covered text node paintable before the Range
      // exists (see __fushiEnsureHighlightPaintable in the selection script).
      if (typeof window.__fushiEnsureHighlightPaintable === 'function') {
        var paintFrom = false;
        for (var segIdx = 0; segIdx < segments.length; segIdx++) {
          if (segments[segIdx].node === startNode) paintFrom = true;
          if (paintFrom) window.__fushiEnsureHighlightPaintable(segments[segIdx].node);
          if (segments[segIdx].node === endNode) break;
        }
      }
      var range = document.createRange();
      range.setStart(startNode, startOffset);
      range.setEnd(endNode, endOffset);
      CSS.highlights.set('fushi-search', new Highlight(range));
      return true;
    } catch (_ignored) {
      return false;
    }
  },
  clearSearchHighlight: function() {
    if (window.__fushiCssHighlightsSupported) {
      try { CSS.highlights.delete('fushi-search'); } catch (_ignored) {}
    }
  },
  restoreToCharOffset: async function(charOffset) {
    await this.ensureReady();
    var target = Number(charOffset);
    // 两段式查找只有 screenIndexForCharOffset 一份（此处曾是逐字重复的第二份，
    // 且已经和 helper 分叉）。恢复独有的进度兜底留在这里：helper 查无 = -1 时，
    // 恢复必须落到某一屏，不能像跟随 / 搜索那样什么都不做。
    var locate = () => {
      var index = this.screenIndexForCharOffset(target);
      return index < 0
        ? this.screenIndexForProgress(this.totalChapterChars ? target / this.totalChapterChars : 0)
        : index;
    };
    this.renderScreen(locate(), true, locate);
    this.notifyRestoreComplete();
  }
});

// boot：initialize 之后跑初次恢复（三选一同分页 mode，R.restoreInitialPosition）。
// 必须在上面的契约实现之后：charOffset 恢复要用 restoreToCharOffset。
R.bootInitializeOnLoad(C, function() {
  return R.restoreInitialPosition(C, false);
});
};

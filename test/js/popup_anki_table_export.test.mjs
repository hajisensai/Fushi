// Issue #6284 真实 DOM 行为测试（jsdom HTML5 解析器）：
// 验证常见多列表格经 popup.js 导出并在 Anki 卡片文档（含 Lapis 与非 Lapis 模板）重新解析后：
//   1. structured-content 三列表格保留 thead/tbody/tfoot、colspan/rowspan、嵌套内容与词典内联样式，
//      外层滚动容器具备宽度上限与横向滚动护栏，表格本体不设 display:block，单元格具备 border-box / break-word；
//   2. HTML / MDX 表格外包滚动容器，不再用正则拼重复 style 属性导致词典原 width/table-layout/text-align/display:none 丢失；
//   3. {popup-selection-html} 选中整表或表内裸 thead/tbody/tr/th/td 时补回 <table> 与滚动容器，
//      经 HTML5 重解析后表格结构与列对齐不丢失。
import { test } from "node:test";
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";
import { readFileSync } from "node:fs";

const popupSrc = readFileSync(
  new URL("../../fushi/assets/popup/popup.js", import.meta.url),
  "utf8",
);
const dictMediaSrc = readFileSync(
  new URL("../../fushi/assets/popup/dict-media.js", import.meta.url),
  "utf8",
);

function structured(content) {
  return JSON.stringify({ type: "structured-content", content });
}

function createPopup(entries, dictionaryStyles = {}) {
  const dom = new JSDOM('<!DOCTYPE html><body><div id="entries-container"></div></body>', {
    runScripts: "outside-only",
    pretendToBeVisual: true,
  });
  const win = dom.window;
  win.flutter_inappwebview = { callHandler: () => Promise.resolve(false) };
  win.matchMedia = (query) => ({
    media: query,
    matches: false,
    addListener() {},
    removeListener() {},
  });
  win.eval(`${dictMediaSrc}\n${popupSrc}\n;currentDictionaryMedia = new Map();`);
  win.lookupEntries = entries;
  win.dictionaryStyles = dictionaryStyles;
  win.hiddenDictionaryNames = [];
  win.embedMedia = true;
  return win;
}

// 模拟 Anki 把导出的字段 HTML 重新解析进卡片 DOM。
function parseAsCard(html) {
  const doc = new JSDOM("<!DOCTYPE html><body></body>").window.document;
  const card = doc.createElement("div");
  card.className = "definition";
  doc.body.append(card);
  card.innerHTML = html;
  return card;
}

test("structured-content 三列表格导出并在 Anki 卡片中重新解析：不溢出、列对齐、保留合并单元格与嵌套内容", () => {
  const entry = {
    expression: "食べる",
    reading: "たべる",
    frequencies: [],
    pitches: [],
    glossaries: [
      {
        dictionary: "活用辞典",
        definitionTags: "",
        termTags: "",
        content: structured([
          {
            tag: "table",
            style: { width: "100%" },
            content: [
              {
                tag: "thead",
                content: [
                  {
                    tag: "tr",
                    content: [
                      { tag: "th", colSpan: 2, content: "活用" },
                      { tag: "th", content: "用例" },
                    ],
                  },
                  {
                    tag: "tr",
                    content: [
                      { tag: "th", content: "形" },
                      { tag: "th", content: "語尾" },
                      { tag: "th", style: { textAlign: "left" }, content: "例文" },
                    ],
                  },
                ],
              },
              {
                tag: "tbody",
                content: [
                  {
                    tag: "tr",
                    content: [
                      { tag: "td", rowSpan: 2, content: "未然" },
                      { tag: "td", style: { textAlign: "center" }, content: "べ" },
                      {
                        tag: "td",
                        content: [
                          { tag: "ruby", content: ["食", { tag: "rt", content: "た" }] },
                          "べない ",
                          { tag: "span", style: { fontWeight: "bold" }, content: "negative" },
                        ],
                      },
                    ],
                  },
                  {
                    tag: "tr",
                    content: [
                      { tag: "td", content: "べよう" },
                      { tag: "td", content: "食べよう（意志）" },
                    ],
                  },
                ],
              },
              {
                tag: "tfoot",
                content: {
                  tag: "tr",
                  content: [{ tag: "td", colSpan: 3, content: "下一段活用" }],
                },
              },
            ],
          },
        ]),
      },
    ],
  };

  const win = createPopup([entry]);
  const single = win.constructSingleGlossaryHtml(0)["活用辞典"];
  const combined = win.constructGlossaryHtml(0);

  for (const [label, html] of [
    ["{glossary}", combined],
    ["{single-glossary}", single],
  ]) {
    const card = parseAsCard(html);
    const table = card.querySelector("table");
    assert.ok(table, `${label}: 必须包含 <table>`);

    const container = table.parentElement;
    assert.equal(container.tagName, "DIV");
    assert.equal(container.style.display, "block");
    assert.equal(container.style.maxWidth, "100%");
    assert.equal(container.style.overflowX, "auto");
    assert.equal(container.style.boxSizing, "border-box");
    assert.match(container.getAttribute("style"), /-webkit-overflow-scrolling\s*:\s*touch/i);
    assert.equal((container.getAttribute("style").match(/display\s*:/gi) || []).length, 1);

    assert.equal(table.style.borderCollapse, "collapse");
    assert.equal(table.style.tableLayout, "auto");
    assert.equal(table.style.maxWidth, "100%");
    assert.equal(table.style.boxSizing, "border-box");
    assert.equal(table.style.width, "100%");
    assert.notEqual(table.style.display, "block");

    const thead = table.querySelector("thead");
    const tbody = table.querySelector("tbody");
    const tfoot = table.querySelector("tfoot");
    assert.ok(thead && tbody && tfoot);
    assert.equal(thead.style.fontWeight, "bold");
    assert.equal(tfoot.style.fontWeight, "bold");

    const ths = table.querySelectorAll("th");
    assert.equal(ths.length, 5);
    assert.equal(ths[0].colSpan, 2);
    assert.equal(ths[4].style.textAlign, "left");
    assert.equal(ths[4].style.boxSizing, "border-box");
    assert.match(ths[4].getAttribute("style"), /overflow-wrap\s*:\s*break-word/i);
    assert.equal(ths[4].style.display, "");

    const tds = table.querySelectorAll("td");
    assert.equal(tds[0].rowSpan, 2);
    assert.equal(tds[1].style.textAlign, "center");
    assert.equal(tds[1].style.boxSizing, "border-box");
    assert.match(tds[1].getAttribute("style"), /overflow-wrap\s*:\s*break-word/i);
    assert.equal(tds[tds.length - 1].colSpan, 3);
    assert.ok(tds[2].querySelector("ruby rt"));
  }
});

test("HTML / MDX 表格导出并在 Anki 卡片中重新解析：外包滚动容器、单 style 合并保留原样式与隐藏列", () => {
  const htmlGlossary =
    '<table class="nlt" style="width:100%;table-layout:fixed">' +
    "<thead><tr>" +
    '<th style="width:20%">見出し</th>' +
    '<th style="width:30%;text-align:center">読み</th>' +
    '<th style="width:50%">解説</th>' +
    '<th style="display:none">隠れ列</th>' +
    "</tr></thead>" +
    "<tbody><tr>" +
    '<td rowspan="2">項目A</td>' +
    '<td style="text-align:right">こうもく</td>' +
    "<td><div>本文<table><tr><td>内1</td><td>内2</td></tr></table></div></td>" +
    '<td style="display:none">999</td>' +
    "</tr><tr>" +
    '<td>よみ2</td><td>解説2</td><td style="display:none">888</td>' +
    "</tr></tbody>" +
    '<tfoot><tr><td colspan="3">注記</td></tr></tfoot>' +
    "</table>";

  const entry = {
    expression: "項目",
    reading: "こうもく",
    frequencies: [],
    pitches: [],
    glossaries: [
      { dictionary: "MDX辞典", definitionTags: "", termTags: "", content: htmlGlossary },
    ],
  };

  const win = createPopup([entry]);
  for (const [label, html] of [
    ["{glossary}", win.constructGlossaryHtml(0)],
    ["{single-glossary}", win.constructSingleGlossaryHtml(0)["MDX辞典"]],
  ]) {
    assert.ok(
      !/<(?:table|th|td|thead|tbody|tfoot)\b[^>]*\bstyle="[^"]*"[^>]*\bstyle="/i.test(html),
      `${label}: 不得产出重复 style 属性`,
    );
    const card = parseAsCard(html);
    const tables = card.querySelectorAll("table");
    assert.equal(tables.length, 2);

    const outer = tables[0];
    const inner = tables[1];
    assert.equal(outer.parentElement.tagName, "DIV");
    assert.equal(outer.parentElement.style.display, "block");
    assert.equal(outer.parentElement.style.maxWidth, "100%");
    assert.equal(outer.parentElement.style.overflowX, "auto");
    assert.equal(outer.parentElement.style.boxSizing, "border-box");
    assert.notEqual(inner.parentElement.style.overflowX, "auto");

    assert.equal(outer.className, "nlt");
    assert.equal(outer.style.borderCollapse, "");
    assert.equal(outer.style.width, "100%");
    assert.equal(outer.style.tableLayout, "fixed");

    const ths = outer.querySelectorAll("th");
    assert.equal(ths[0].style.width, "20%");
    assert.equal(ths[1].style.textAlign, "center");
    assert.equal(ths[3].style.display, "none");

    const tds = outer.querySelectorAll("td");
    assert.equal(tds[0].rowSpan, 2);
    assert.equal(tds[1].style.textAlign, "right");
    assert.equal(tds[5].style.display, "none");
  }
});

test("{popup-selection-html} 选区含表内裸 thead/tbody：经 HTML5 重解析后保留完整表格与滚动容器", () => {
  const win = createPopup([]);
  const doc = win.document;

  const tpl = doc.createElement("template");
  tpl.innerHTML =
    "<table><thead><tr><th>列1</th><th>列2</th><th>列3</th></tr></thead>" +
    "<tbody><tr><td>A</td><td>B</td><td>C</td></tr></tbody></table>";
  const srcTable = tpl.content.querySelector("table");

  const frag = doc.createDocumentFragment();
  frag.append(srcTable.querySelector("thead").cloneNode(true));
  frag.append(srcTable.querySelector("tbody").cloneNode(true));

  const html = win.serializeSelectionHtml([{ fragment: frag, dictName: "辞典" }]);
  const card = parseAsCard(html);
  const table = card.querySelector("table");
  assert.ok(table, "裸 thead+tbody 必须补回 <table>，经 HTML5 重解析后不丢失");
  assert.equal(table.querySelectorAll("thead th").length, 3);
  assert.equal(table.querySelectorAll("tbody td").length, 3);
  assert.equal(table.parentElement.style.overflowX, "auto");
  assert.equal(table.parentElement.style.maxWidth, "100%");
  assert.equal(table.style.borderCollapse, "");
});

test("{popup-selection-html} 在表格里拖选：补回的是那张表自己的空壳，词典按表格 class 写的规则照常命中", () => {
  const win = createPopup([], { "辞典": ".nlt td { border: none; }" });
  const doc = win.document;
  const host = doc.createElement("div");
  host.setAttribute("data-dictionary", "辞典");
  host.innerHTML =
    '<table class="nlt" id="t1" onclick="x()" data-fushi-entry="0" style="width:80%"><tbody>' +
    "<tr><td>A</td><td>B</td></tr><tr><td>C</td><td>D</td></tr></tbody></table>";
  doc.body.append(host);
  const rows = host.querySelectorAll("tr");
  const range = doc.createRange();
  range.setStart(rows[0].cells[1].firstChild, 0);
  range.setEnd(rows[1].cells[0].firstChild, 1);
  const html = win.snapshotSelectionHtml({ rangeCount: 1, isCollapsed: false, getRangeAt: () => range });

  const table = parseAsCard(html).querySelector("table");
  assert.ok(table);
  assert.equal(table.className, "nlt");
  assert.equal(table.style.width, "80%");
  for (const name of ["id", "onclick", "data-fushi-entry"]) assert.equal(table.hasAttribute(name), false, name);
  assert.equal(table.rows.length, 2);
});

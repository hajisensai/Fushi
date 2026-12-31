// 释义里点词带上「被点处那一句」：assets/popup/selection.js 的 selectFromPosition 把
// getSentence 的结果作为 textSelected 第 4 参交给宿主（反馈 TnKWBi4C-9）。
//
// 症状：查词页在释义里点「世間知らず」叠出的浮层制卡，Sentence 字段恒空——宿主拿不到
// 被点处的句子。修：selection.js 在取词同一个归一后的起点上取句，随 textSelected 上报；
// 查词页 / 独立查词窗把它记进该浮层 entry（DictionaryPopupEntry.contextSentence），
// 制卡时补 `{sentence}`。
//
// 在最小 fake DOM（test/lookup/selection_fake_dom.js）里真执行 assets/popup/selection.js。
//
// 运行：node fushi/test/dictionary/popup_selection_context_sentence_test.js

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { el, text, loadSelectionScript } = require('../lookup/selection_fake_dom.js');

const src = fs.readFileSync(path.join(__dirname, '../../assets/popup/selection.js'), 'utf8');

// 从 [node] 的 [offset] 起取词，返回 textSelected 的全部参数（去掉 rect）。
function scan(paragraph, node, offset) {
  const calls = [];
  const sel = loadSelectionScript(src, paragraph, (...args) => { calls.push(args); });
  sel.selection = null;
  sel.selectFromPosition(node, offset, 16);
  assert.ok(sel.selection, 'selectFromPosition 必须产生选区');
  assert.strictEqual(calls.length, 1, 'textSelected 恰好发一次');
  const [name, query, , , sentence] = calls[0];
  return { name, query, sentence, selectionSentence: sel.selection.sentence };
}

// ① 释义段里点句中的词：第 4 参是被点处所在的那一句（不含前一句 / 后一句）。
{
  const t = text('（名）経験が浅い。まだ世間知らずの若者だ。大人になる。');
  const p = el('div', [t], 'glossary-content');
  const r = scan(p, t, t.textContent.indexOf('世間'));
  assert.strictEqual(r.name, 'textSelected');
  assert.strictEqual(r.query.startsWith('世間知らず'), true);
  assert.strictEqual(r.sentence, 'まだ世間知らずの若者だ。',
    'textSelected 第 4 参必须是被点处那一句');
  assert.strictEqual(r.selectionSentence, r.sentence, 'selection.sentence 与上报一致');
}

// ② 句子跨多个文本节点（释义里的 <b> / <span>）照样拼回整句。
{
  const head = text('子どもは');
  const word = text('世間');
  const tail = text('を知らない。次の文。');
  const p = el('p', [head, el('b', [word]), tail]);
  const r = scan(p, word, 0);
  assert.strictEqual(r.sentence, '子どもは世間を知らない。');
}

// ③ 没有段落级祖先（findParagraph 为 null）：取词时不算句，给空串——浏览器扩展页面悬停
//    扫描每换一个词都会走到这里，它制卡时才自己调 getSentence。
{
  const t = text('世間知らずの若者だ。');
  const loose = el('span', [t]);
  const r = scan(loose, t, 0);
  assert.strictEqual(r.sentence, '', '无段落祖先时第 4 参为空串');
}

// ── BUG-6393：不在 <p> 里的词，句子止于渲染上的块边界 ──
const styled = (node, computed) => Object.assign(node, { computed });
const block = (tag, children, className) => styled(el(tag, children, className), { display: 'block' });
function sentenceOf(root, node, word) {
  return loadSelectionScript(src, root).getSentence(node, node.textContent.indexOf(word));
}

// ④ YouTube 标题：<h1><yt-formatted-string>，无句末标点，前后全是别的块。
{
  const title = text('Self-Education: a system to outlearn anyone');
  const page = block('div', [
    block('div', ['跳过导航']),
    block('h1', [el('yt-formatted-string', [title])]),
    block('div', ['Odysseas 44.7万位订阅者']),
  ]);
  assert.strictEqual(sentenceOf(page, title, 'system'), 'Self-Education: a system to outlearn anyone');
}

// ⑤ 块内仍跨行内标签拼整句；隐藏 / 脱离文档流的文字跳过，不混入也不截断；
//    ::after 图标不断句。
{
  const word = text('system');
  const link = styled(el('a', [word]), { content: '"↗"' });
  const page = block('div', [
    block('div', ['Before']),
    block('div', [
      'First. A good ', link,
      styled(el('span', ['hidden.']), { display: 'none' }),
      styled(el('span', ['(opens in new window)']), { display: 'block', position: 'absolute' }),
      ' helps you',
    ]),
    block('div', ['After']),
  ]);
  assert.strictEqual(sentenceOf(page, word, 'system'), 'A good system helps you');
}

// ⑥ 起点自己就在浮层里（absolute）：照样取得到，且不越出浮层。
{
  const tip = text('floating words here');
  const page = block('div', ['Under', styled(el('div', [tip]), { display: 'block', position: 'absolute' })]);
  assert.strictEqual(sentenceOf(page, tip, 'words'), 'floating words here');
}

// ⑦ 释义里的列表项各自成句，不把相邻义项拼在一起。
{
  const b = text('警报系统 alarm');
  const li = (child) => styled(el('li', [child]), { display: 'list-item' });
  const page = block('div', [el('ul', [li('a group of parts'), li(b), li('railway')])], 'glossary-content');
  assert.strictEqual(sentenceOf(page, b, 'alarm'), '警报系统 alarm');
}

// ⑧ 天城文句号 । / ॥ 正确切分上下文例句。
{
  const t = text('पहला वाक्य। वह किताबें पढ़ता है। अगला वाक्य॥');
  const p = el('p', [t]);
  const r = scan(p, t, t.textContent.indexOf('किताबें'));
  assert.strictEqual(r.sentence, 'वह किताबें पढ़ता है।',
    '天城文 danda 必须切出当前句');
}

console.log('all assertions passed');

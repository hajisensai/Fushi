const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

function setup() {
  const elements = new Map();
  const $ = id => {
    if (!elements.has(id)) elements.set(id, {
      value: '', options: [{}], add(item) { this.options.push(item); },
      addEventListener(type, fn) { this[type] = fn; }, dispatchEvent() {},
      querySelectorAll() { return ['word','reading','meaning','before','current','after'].map(k => $('#mine-'+k)); },
    });
    return elements.get(id);
  };
  const posts = [];
  let answer = {result: 'success'};
  const ctx = vm.createContext({window: {}, $, Event: class {}, Option: class {
    constructor(label, value) { this.label = label; this.value = value; }
  }, T: key => key, guard: fn => fn, toast: () => {}, post: async (name, body) => {
    posts.push({name,body});
    return name === 'host/mine/targets' ? {review:[{profile:'jp',name:'JP',decks:['日本語']}]} : answer;
  }});
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'mining-draft.js'), 'utf8'), ctx);
  const ui = fs.readFileSync(path.join(__dirname, '../../packages/fushi_server/lib/src/admin/web_ui.dart'), 'utf8');
  vm.runInContext(ui.slice(ui.indexOf('function initMiningDraft(){'),ui.indexOf('async function loadSrs(){')), ctx);
  return {$, posts, respond: result => {answer = {result};}};
}

test('WebUI draft previews without writes, validates, dispatches once and keeps rejected edits', async () => {
  const {$, posts, respond} = setup();
  const submit = $('#mine-submit');
  $('#mine-word').value = '語';
  $('#mine-current').value = '  ';
  await submit.onclick();
  assert.equal(posts.length, 0);
  $('#mine-current').value = '例句';
  $('#mine-before').value = '前文';
  $('#mine-after').value = '後文';
  $('#mine-meaning').value = '<a>';
  $('#mine-editor').input();
  assert.ok($('#mine-preview').textContent.includes('前文\n例句\n後文'));
  assert.equal(posts.length, 0);
  await $('#mine-load').onclick();
  $('#mine-destination').value = '2';
  respond('duplicate');
  await Promise.all([submit.onclick(), submit.onclick()]);
  assert.equal(posts.length, 2);
  const {name,body} = posts[1];
  assert.equal(name, 'host/mine');
  assert.equal(body.target.deck, '日本語');
  assert.equal(body.target.profile, 'jp');
  assert.equal(body.fields.glossaryFirst, '&lt;a&gt;');
  assert.equal(body.sentence, '前文\n例句\n後文');
  assert.equal($('#mine-current').value, '例句');
  respond('success');
  await submit.onclick();
  assert.equal($('#mine-current').value, '');
  assert.equal(submit.disabled, true);
});

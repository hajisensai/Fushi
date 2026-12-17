const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

// 这些单测只加载 popup.js 的一个子系统。各片段共用真桥派发，不能在测试里
// 自造全能力替身，否则会漏掉某个宿主没有声明自己实际消费的能力。
const popupSource = fs.readFileSync(path.join(__dirname, '../vendor/popup.js'), 'utf8');

function section(first, last, includeLast = false) {
  const start = popupSource.indexOf(first);
  const end = popupSource.indexOf(last, start + first.length);
  assert.ok(start >= 0 && end > start, `vendor/popup.js 缺少片段 ${first} … ${last}`);
  return popupSource.slice(start, includeLast ? end + last.length : end);
}

const popupBridgeSource = section('function fushiHasBridge(', 'window.__fushiReportJsError = function(');
const popupAudioSource = popupBridgeSource + section(
  'function playWordAudio(', 'window.__fushiPlayWordAudioUrl = playWordAudio;', true);

module.exports = { popupSource, popupBridgeSource, popupAudioSource };

'use strict';
// node 行为测试读阅读器引擎 JS 的唯一入口：`fushi/assets/reader_engine/<name>.js`
// （装配顺序见同目录 manifest.json）。引擎 JS 是真源码文件，测试直接读文件，不再从
// Dart 字符串里按标记切。
const fs = require('fs');
const path = require('path');

const ENGINE_DIR = path.resolve(__dirname, '../../assets/reader_engine');

/** `<name>.js` 的内容（统一 LF）。 */
function engineFile(name) {
  return fs
    .readFileSync(path.join(ENGINE_DIR, name + '.js'), 'utf8')
    .replace(/\r\n/g, '\n');
}

/** 多个引擎文件按给定顺序首尾相接（各段之间一个换行）。 */
function engineFiles(...names) {
  return names.map(engineFile).join('\n');
}

/**
 * 改动前 `reader_pagination_scripts.dart` 里那几段 JS 的同序拼接：共用方法（core）、
 * 分页 shell、连续 shell。按出现次序切方法的测试（如 `paginate` 第 0 个 = 分页、第 1 个
 * = 连续）沿用同一顺序。
 */
function paginationSources() {
  return engineFiles('core', 'mode_paginated', 'mode_continuous');
}

module.exports = { ENGINE_DIR, engineFile, engineFiles, paginationSources };

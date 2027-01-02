// 守卫测试共用：读仓库里 .mjs / .js 源文件的 import 关系。
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';

/** 去掉注释（行注释只认行首或空白之后的，不伤字符串里的 https://）。 @param {string} src @returns {string} */
export function stripComments(src) {
  return src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|\s)\/\/.*$/gm, '$1');
}

/** 一个文件按相对路径 import 的文件（绝对路径）。 @param {string} file @returns {string[]} */
export function importsOf(file) {
  const code = stripComments(readFileSync(file, 'utf8'));
  return [...code.matchAll(/^\s*(?:import|export)\b(?:[^'";()]*\bfrom)?\s*['"](\.[^'"]+)['"]/gm)].map((m) => resolve(dirname(file), m[1]));
}

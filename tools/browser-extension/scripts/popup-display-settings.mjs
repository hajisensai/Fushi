import fs from 'node:fs';
import path from 'node:path';

// 只接受描述表中三种有明确定义的 Dart 类型与字面量字段。整段消费，不能因
// 某一行改了格式 / 类型而悄悄少发一个设置。Dart 侧另用真实对象对照生成的 JSON。
// 每行第四列 = 改了只需重排、不用重建词条（kPopupLayoutOnlyGlobals）。
export function popupDisplaySettings(source) {
  const code = source.replace(/\/\/[^\n]*/g, '');
  const layoutBody = code.match(/\bkPopupLayoutOnlyGlobals\s*=\s*<String>\{([\s\S]*?)\};/)?.[1];
  if (!layoutBody) throw new Error('缺少 kPopupLayoutOnlyGlobals');
  const layoutOnly = new Set([...layoutBody.matchAll(/'([a-zA-Z_]\w*)'/g)].map((m) => m[1]));
  const body = code.match(
    /\bkPopupDisplaySettings\s*=\s*<PopupSetting<Object>>\[([\s\S]*?)\];/
  )?.[1]?.trim();
  if (!body) throw new Error('缺少 kPopupDisplaySettings');
  const item = /PopupSetting<(bool|int|List<String>)>\(\s*jsGlobal:\s*'([a-zA-Z_]\w*)',\s*themeKey:\s*'(--fushi-[a-z-]+)',\s*read:\s*\w+,?\s*\),?\s*/y;
  const settings = [];
  const names = new Set();
  const keys = new Set();
  while (item.lastIndex < body.length) {
    const start = item.lastIndex;
    const match = item.exec(body);
    if (!match) throw new Error('无法读取弹窗显示设置 ' + body.slice(start, start + 100));
    const [, type, jsGlobal, themeKey] = match;
    if (names.has(jsGlobal) || keys.has(themeKey)) {
      throw new Error('重复的弹窗显示设置 ' + jsGlobal + ' / ' + themeKey);
    }
    names.add(jsGlobal);
    keys.add(themeKey);
    settings.push([jsGlobal, themeKey, type, layoutOnly.has(jsGlobal)]);
  }
  for (const name of layoutOnly) {
    if (!names.has(name)) throw new Error('kPopupLayoutOnlyGlobals 里没有这项弹窗显示设置 ' + name);
  }
  return settings;
}

export function syncPopupDisplaySettings({ repo, checkOnly, actions }) {
  const dart = path.join(repo, 'fushi/lib/src/lookup/popup_display_settings.dart');
  const file = path.join(repo, 'tools/browser-extension/vendor/dict-media.js');
  const table = popupDisplaySettings(fs.readFileSync(dart, 'utf8'));
  const js = fs.readFileSync(file, 'utf8');
  const region = /^const fushiPopupDisplaySettings = \[[\s\S]*?^\];/gm;
  if (js.match(region)?.length !== 1) throw new Error('扩展弹窗显示设置生成区缺失或重复');
  const generated = [
    'const fushiPopupDisplaySettings = [',
    table.map((row) => '    ' + JSON.stringify(row)).join(',\n'),
    '];',
  ].join('\n');
  const next = js.replace(region, generated);
  if (js === next) return 0;
  if (!checkOnly) fs.writeFileSync(file, next);
  actions.push((checkOnly ? '漂移' : '已重生成') + ': vendor/dict-media.js 弹窗显示设置');
  return 1;
}

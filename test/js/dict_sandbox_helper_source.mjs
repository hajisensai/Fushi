// 从 popup.js 源码取出真正注入沙箱 srcdoc 的辅助脚本 DICT_SANDBOX_HELPER_JS。
// 它是模板串常量，里面拼了父文档常量 __FUSHI_NON_RENDERED_TEXT_HOSTS（沙箱 visibleText 与
// 父文档 __fushiGlossaryNodeEmpty 共用的那份，BUG-6133），所以连同这个常量一起按模板串求值。
// 使用方：test/js 下的沙箱测试、fushi/test/pages/popup_dict_sandbox_harness.mjs。

/**
 * @param {string} popupSource popup.js 的源码文本
 * @returns {string} 运行时塞进 srcdoc 的辅助脚本源码
 */
export function dictSandboxHelperJs(popupSource) {
  const literal = /const DICT_SANDBOX_HELPER_JS = (`[\s\S]*?`);/.exec(popupSource);
  if (!literal) throw new Error('DICT_SANDBOX_HELPER_JS literal not found in popup.js');
  const hosts = /const __FUSHI_NON_RENDERED_TEXT_HOSTS = ('[^']*');/.exec(popupSource);
  if (!hosts) throw new Error('__FUSHI_NON_RENDERED_TEXT_HOSTS not found in popup.js');
  // 两段都是仓库里 popup.js 的字面量（不是外部输入），按 JS 求值与运行时一致。
  return new Function(`const __FUSHI_NON_RENDERED_TEXT_HOSTS = ${hosts[1]}; return ${literal[1]};`)();  // NOSONAR: evaluates the repo's own popup.js literals
}

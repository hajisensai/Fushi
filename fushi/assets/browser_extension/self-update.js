// BUG-1079：扩展自更新状态机（纯函数，node 可测）。
// 背景：background.js 的自更新此前用「对某 remote build reload 过一次就永不重试」的 latch
// 防死循环，但 reload 失败（磁盘副本没刷成 / 用户从别的目录加载 / 浏览器拒绝 reload）后
// 会永久停在旧版且零提示。这里把决策抽成纯函数：
// - 同一 remote build 仍只 reload 一次（防无限 reload 循环不变）；
// - 已 reload 过仍不一致 → 判定自更新失效（stale），由调用方落 chrome.storage 提示用户；
// - 恢复一致 → clear，由调用方清除 stale 提示；
// - 从 .crx 安装的副本不跟磁盘走：重载没用，直接提示重新安装 .crx；
// - 重载前先看磁盘：磁盘不是新 build 就不重载，持续不是则提示加载的目录不对（BUG-6330）。
(function (root, factory) {
  var api = factory();
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (root) root.FUSHI_SELF_UPDATE = api;
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  var actions = Object.freeze({
    none: 'none',       // 任一侧缺指纹 / 录制中：什么都不做（向后兼容，绝不空转）
    probe: 'probe',     // 两侧不一致、还没看磁盘：调用方读磁盘指纹后带着它再问一次
    wait: 'wait',       // 磁盘还不是新 build：不重载、不消耗机会，下次心跳再看
    reload: 'reload',   // 磁盘已是新 build：chrome.runtime.reload() 从磁盘拉新
    stale: 'stale',     // 已为该 build reload 过仍不一致：自更新失效，提示用户手动重载
    clear: 'clear',     // 两侧一致：清除 stale 提示（自更新已生效 / 用户已手动重载）
  });

  // stale.reason：扩展目录里始终不是 Fushi 公布的那一版 = 加载的不是 Fushi 维护的目录。
  var WRONG_DIR = 'wrong-dir';
  // stale.reason：从 .crx 安装的，浏览器里是它自己的拷贝，只能重新安装。
  var PACKED = 'packed';
  // 磁盘与公布的指纹不一致持续这么久才下结论。现在的 app 先写完磁盘再公布；旧版 app 先公布
  // 后写盘，写盘只要几秒，这里留足三次心跳。
  var DISK_SETTLE_MS = 3 * 60 * 1000;

  // remote = server 下发的内置指纹（extensionBuild）；local = 当前加载副本的
  // FUSHI_DEFAULTS.build；reloadedFor = storage 里记录的「已为哪个 build reload 过」；
  // recording = 正在逐句回放录制（reload 会杀 offscreen 录制，跳过本轮）；
  // disk = { build, pending, now }：build 是重载真正会加载到的那份（扩展目录里
  // fushi-defaults.js 的指纹，读不出为 null），pending 是上次 wait 返回、由调用方存下的
  // { remote, since }。BUG-6330：每个 build 只有一次重载机会，磁盘没就位时不能用掉。
  // packed = detectPacked() 的结果：true 从 .crx 安装 / false 加载已解压 / null 不知道。
  // 不知道时照样按磁盘重载，但不下「目录不对」的结论。
  function decide(remote, local, reloadedFor, recording, disk, packed) {
    if (!remote || !local) return { action: actions.none };
    if (remote === local) return { action: actions.clear };
    if (recording) return { action: actions.none };
    if (packed === true) {
      return { action: actions.stale, stale: { remote: remote, local: local, reason: PACKED } };
    }
    if (!disk) return { action: actions.probe };
    if (disk.build !== remote) {
      var prev = disk.pending;
      var pending = prev && prev.remote === remote && prev.since <= disk.now
          ? prev : { remote: remote, since: disk.now };
      if (packed === false && disk.now - pending.since >= DISK_SETTLE_MS) {
        return { action: actions.stale, stale: { remote: remote, local: local, reason: WRONG_DIR } };
      }
      return { action: actions.wait, pending: pending };
    }
    if (reloadedFor === remote) {
      return { action: actions.stale, stale: { remote: remote, local: local } };
    }
    return { action: actions.reload };
  }

  // BUG-1079：/api/extension/status 请求体——扩展自报「浏览器中实际加载的版本」。
  // 此前写死 '{}'，app 端无从得知浏览器里跑的是哪个 build。旧 app 忽略 body，向后兼容。
  // packed 只在确知时带上，app 端版本卡据此给「重新加载」或「重新安装 .crx」的指引。
  function statusRequestBody(defaults, manifestVersion, packed) {
    var body = {};
    if (defaults && typeof defaults.build === 'string' && defaults.build) {
      body.build = defaults.build;
    }
    if (typeof manifestVersion === 'string' && manifestVersion) {
      body.version = manifestVersion;
    }
    if (typeof packed === 'boolean') body.packed = packed;
    return JSON.stringify(body);
  }

  // 这份扩展是从 .crx 安装的（true）还是「加载已解压」的（false）；浏览器没给出时 null。
  // chrome.management.getSelf 不需要 management 权限；installType 只有 'development' 是已解压
  // （https://developer.chrome.com/docs/extensions/reference/api/management#type-ExtensionInstallType）。
  async function detectPacked(chromeApi) {
    try {
      var type = (await chromeApi.management.getSelf()).installType;
      if (type === 'development') return false;
      return ['normal', 'admin', 'sideload', 'other'].indexOf(type) >= 0 ? true : null;
    } catch (_) {
      return null; // 这个浏览器没有该 API
    }
  }

  // options 页「版本与更新」卡片：把自更新链路的状态翻成用户可读文案（纯函数，node 可测）。
  // 三态：stale（自动更新失效，需手动重载）/ dev（无内容指纹的开发副本，不参与自动更新）/
  // ok（正常：Fushi 升级 → 磁盘副本刷新 → 扩展自动 reload）。
  // 文案走 i18n.js（fushiT）；node 测试壳没装时退回键名。
  function tr(key, params) {
    var g = typeof self !== 'undefined' ? self : (typeof window !== 'undefined' ? window : globalThis);
    return (g && typeof g.fushiT === 'function') ? g.fushiT(key, params) : key;
  }

  function describeUpdateState(defaults, stale, packed) {
    var build = (defaults && typeof defaults.build === 'string' && defaults.build)
        ? defaults.build : '';
    var short = function (s) { return String(s || '').slice(0, 8); };
    if (stale && stale.remote && stale.reason === PACKED) {
      return {
        tone: 'warn', title: tr('upd_packed_stale_title'), detail: tr('upd_packed_stale_detail'), build: build,
      };
    }
    if (stale && stale.remote && stale.reason === WRONG_DIR) {
      return {
        tone: 'warn',
        title: tr('upd_wrong_dir_title'),
        detail: tr('upd_wrong_dir_detail', {
          remote: short(stale.remote), local: short(stale.local) || tr('upd_unknown_build'),
        }),
        build: build,
      };
    }
    if (stale && stale.remote) {
      return {
        tone: 'warn',
        title: tr('upd_stale_title'),
        detail: tr('upd_stale_detail', {
          remote: short(stale.remote), local: short(stale.local) || tr('upd_unknown_build'),
        }),
        build: build,
      };
    }
    if (!build) {
      return {
        tone: 'neutral',
        title: tr('upd_dev_copy_title'),
        detail: tr('upd_dev_copy_detail'),
        build: '',
      };
    }
    if (packed === true) {
      return {
        tone: 'neutral', title: tr('upd_packed_title'), detail: tr('upd_packed_detail'), build: build,
      };
    }
    return {
      tone: 'ok',
      title: tr('upd_auto_title'),
      detail: tr('upd_auto_detail'),
      build: build,
    };
  }

  return {
    actions: actions,
    WRONG_DIR: WRONG_DIR,
    PACKED: PACKED,
    detectPacked: detectPacked,
    DISK_SETTLE_MS: DISK_SETTLE_MS,
    decide: decide,
    statusRequestBody: statusRequestBody,
    describeUpdateState: describeUpdateState,
  };
});

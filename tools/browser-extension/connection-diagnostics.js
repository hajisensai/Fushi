(function (root, factory) {
  var api = factory();
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (root) root.FUSHI_CONNECTION = api;
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  var states = Object.freeze({
    connected: 'connected',
    legacy: 'legacy',
    offline: 'offline',
    unauthorized: 'unauthorized',
    // 403：app 的网络访问策略（fushi_api_server.dart _networkAccessMiddleware）拒绝了这个来源地址，
    // 与密钥无关——鉴权中间件根本没跑到。解法在 Fushi 的「允许连接」设置里，不是扩展里的密钥。
    forbidden: 'forbidden',
    yomitanConflict: 'yomitan-conflict',
    wrongService: 'wrong-service',
    // BUG-3146：端口上有东西在听，但状态探测在时限内没回话（app 在跑却卡住 / 被系统挂起）。
    // 只由 background 的限时诊断给出，classify 不产出它——classify 拿到的是已完成的响应。
    noResponse: 'no-response',
    // 手动填的地址解析不出来（connection-address.js 的错误码在 reason 里）：没有可发请求的 base。
    // 同样只由 background 给出。
    invalidAddress: 'invalid-address',
  });

  // 这次连的是谁——文案按它分三类，判据只在 targetOf 写一次：
  //   server  状态回包自报 hostKind:'server'（fushi_server）；
  //   manual  地址是用户手动填的，对面是 app 还是服务端不知道（连不上 / 旧版没有 hostKind）；
  //   auto    安装助手写的自动配置，即本机的 Fushi app。
  // 只有 auto 的解法在本机 app 的「本机服务」里，另两类不能把用户往那里指。
  var targets = Object.freeze({ auto: 'auto', manual: 'manual', server: 'server' });
  var SERVER_HOST_KIND = 'server';
  function targetOf(connection) {
    var c = connection || {};
    if (c.hostKind === SERVER_HOST_KIND) return targets.server;
    return c.manual && (c.manual.host || c.manual.port) ? targets.manual : targets.auto;
  }

  // 状态回包里的 hostKind；app（新旧都一样）不带这个字段 → null。
  function hostKindOf(status) {
    return status && status.app === 'fushi' && status.hostKind === SERVER_HOST_KIND ? SERVER_HOST_KIND : null;
  }

  // 扩展专用 token 越界时 fushi_server 回 403 的机读码（正文 {"error": code}）。
  var SCOPE_CODE = 'credential_scope';

  function classify(primary, legacy, version, networkError) {
    if (networkError) return states.offline;
    if (primary && primary.status === 200 && primary.body &&
        primary.body.app === 'fushi') {
      return states.connected;
    }
    if ((primary && primary.status === 403) || (legacy && legacy.status === 403)) {
      return states.forbidden;
    }
    if ((primary && primary.status === 401) || (legacy && legacy.status === 401)) {
      return states.unauthorized;
    }
    if (legacy && legacy.status === 200 && legacy.body && legacy.body.type === 'dictionaryResult') {
      return states.legacy;
    }
    if (version && version.status === 200 && version.body && version.body.version != null) {
      return states.yomitanConflict;
    }
    return states.wrongService;
  }

  // 403 的具体原因：app 回纯文本 body（_accessDeniedMessage 三种固定文案），fushi_server 回 JSON 码。认不出（旧 app / 别的
  // 403 来源）→ null，文案退到通用说明。
  var forbiddenReasons = Object.freeze({ noKey: 'no-key', notAllowed: 'not-allowed', localOnly: 'local-only', scope: 'scope' });
  function forbiddenReason(primary, legacy) {
    var hit = (primary && primary.status === 403) ? primary : ((legacy && legacy.status === 403) ? legacy : null);
    if (hit && hit.body && hit.body.error === SCOPE_CODE) return forbiddenReasons.scope;
    var text = hit && typeof hit.text === 'string' ? hit.text : '';
    if (text.indexOf('until an API key is set') >= 0) return forbiddenReasons.noKey;
    if (text.indexOf('not in the Fushi API allowed networks') >= 0) return forbiddenReasons.notAllowed;
    if (text.indexOf('only accepts requests from this device') >= 0) return forbiddenReasons.localOnly;
    return null;
  }

  // 文案走 i18n.js（fushiT）；node 测试壳没装时退回键名。
  function tr(key, params) {
    var g = typeof self !== 'undefined' ? self : (typeof window !== 'undefined' ? window : globalThis);
    return (g && typeof g.fushiT === 'function') ? g.fushiT(key, params) : key;
  }

  function anyManual(manual) {
    return !!manual && !!(manual.host || manual.port || manual.token);
  }

  /**
   * 状态卡该不该给「恢复自动配置」（清掉 options 里手动保存的 host / port / token，改连本机的 Fushi app）。
   * 只在它真能解决当前状态时给：它会一并清掉手填的 token，而服务端的 token 只显示一次，清了就找不回来。
   *   · 连的是 fushi_server（自报过 hostKind，或回了扩展 token 的越界码）→ 从不给；
   *   · 401：只有连的是自动配置的地址、手填的 token 过期时才给。地址也是手填的，要改的是那边的 token；
   *   · 403 只看来源地址：手动改过 host 时，自动配置指向的本机回环恒被放行；
   *   · 端口被 Yomitan 占了 / 存着的地址解析不出来：换回自动配置的地址即可；
   *   · 手填的地址连不上 / 答话的不是 Fushi：毛病在那台机器或地址上，恢复自动配置等于换一台连，不给
   *     （连接表单里另有同名按钮，想换回本机的用户自己点）。
   * @param {{state: string, manual?: object|null, hostKind?: string|null, reason?: string|null}} connection
   * @returns {boolean}
   */
  function autoConfigFixable(connection) {
    var c = connection || {};
    var manual = c.manual;
    var target = targetOf(c);
    if (!manual || target === targets.server || c.reason === forbiddenReasons.scope) return false;
    if (c.state === states.unauthorized) return target === targets.auto && anyManual(manual);
    if (c.state === states.forbidden) return !!manual.host;
    if (c.state === states.yomitanConflict || c.state === states.invalidAddress) {
      return target === targets.manual;
    }
    return false;
  }

  function isHttps(base) { return /^https:/i.test(String(base || '')); }

  // 地址解析失败的说明（设置页的输入框下方与状态卡共用）。
  var addressErrorKeys = Object.freeze({
    scheme: 'opt_address_err_scheme',
    userinfo: 'opt_address_err_userinfo',
    path: 'opt_address_err_path',
    port: 'opt_address_err_port',
  });
  function addressErrorText(error) {
    return tr(addressErrorKeys[error] || 'opt_address_err_invalid');
  }

  /**
   * 状态卡（设置页 / 工具栏菜单）的标题与说明。
   * @param {{state: string, base?: string, port?: number, manual?: object|null, reason?: string|null,
   *   hostKind?: string|null}} connection background 的连接诊断
   * @returns {{title: string, detail: string, tone: string}}
   */
  function copy(connection) {
    var c = connection || {};
    var state = c.state;
    var target = targetOf(c);
    var remote = target !== targets.auto;
    var address = { address: c.base || '' };
    var p = Number(c.port) || 19633;
    if (state === states.connected) {
      return target === targets.server
        ? { title: tr('conn_state_connected_server_title'), detail: tr('conn_state_connected_server_detail'), tone: 'good' }
        : { title: tr('conn_state_connected_title'), detail: tr('conn_state_connected_detail'), tone: 'good' };
    }
    if (state === states.legacy) {
      return { title: tr('conn_state_legacy_title'), detail: tr('conn_state_legacy_detail'), tone: 'good' };
    }
    if (state === states.unauthorized) {
      if (remote) {
        return {
          title: tr('conn_state_unauthorized_remote_title'),
          detail: tr(target === targets.server
            ? 'conn_state_unauthorized_server_detail' : 'conn_state_unauthorized_manual_detail'),
          tone: 'warn',
        };
      }
      // 只手动填过 token：恢复自动配置即可（设置页状态卡就地给按钮）。什么都没填：background 已重读过
      // 磁盘上的自动配置仍被拒，说明 Fushi 没有把当前密钥写进这份扩展目录——重新运行安装助手。
      return {
        title: tr('conn_state_unauthorized_title'),
        detail: tr(anyManual(c.manual) ? 'conn_state_unauthorized_detail' : 'conn_state_unauthorized_auto_detail'),
        tone: 'warn',
      };
    }
    if (state === states.forbidden) {
      // 来源地址白名单是 app 的功能；服务端的 403 说的是这枚 token 不能用。
      if (target === targets.server || c.reason === forbiddenReasons.scope) {
        return {
          title: tr('conn_state_unauthorized_remote_title'),
          detail: tr('conn_state_unauthorized_server_detail'),
          tone: 'danger',
        };
      }
      var key = c.reason === forbiddenReasons.noKey ? 'conn_state_forbidden_no_key_detail'
        : c.reason === forbiddenReasons.notAllowed ? 'conn_state_forbidden_not_allowed_detail'
          : c.reason === forbiddenReasons.localOnly ? 'conn_state_forbidden_local_only_detail'
            : 'conn_state_forbidden_detail';
      return { title: tr('conn_state_forbidden_title'), detail: tr(key), tone: 'danger' };
    }
    if (state === states.yomitanConflict) {
      return {
        title: tr('conn_state_yomitan_title'),
        detail: tr('conn_state_yomitan_detail', { port: p }),
        tone: 'danger',
      };
    }
    if (state === states.invalidAddress) {
      return { title: tr('conn_state_invalid_address_title'), detail: addressErrorText(c.reason), tone: 'danger' };
    }
    if (state === states.noResponse) {
      return remote
        ? {
          title: tr('conn_state_no_response_remote_title', address),
          detail: tr('conn_state_no_response_remote_detail'), tone: 'warn',
        }
        : { title: tr('conn_state_no_response_title'), detail: tr('conn_state_no_response_detail'), tone: 'warn' };
    }
    if (state === states.wrongService) {
      return {
        title: remote ? tr('conn_state_wrong_service_remote_title', address) : tr('conn_state_wrong_service_title'),
        detail: remote
          ? tr('conn_state_wrong_service_remote_detail', address)
          : tr('conn_state_wrong_service_detail', { port: p }),
        tone: 'danger',
      };
    }
    if (remote) {
      // https 连不上最常见的是证书不受信任：service worker 的请求不认用户在标签页里点过的「继续前往」。
      return {
        title: tr('conn_state_offline_remote_title', address),
        detail: tr(isHttps(c.base) ? 'conn_state_offline_https_detail'
          : target === targets.server ? 'conn_state_offline_server_detail' : 'conn_state_offline_manual_detail'),
        tone: 'warn',
      };
    }
    return {
      title: tr('conn_state_offline_title'),
      detail: tr('conn_state_offline_detail'),
      tone: 'warn',
    };
  }

  // 这个 host 没有请求的端点：404 / 405，或扩展 token 的权限不含它（fushi_server 对没开放的端点回越界码）。
  function endpointMissing(resp) {
    var status = resp && resp.status;
    return status === 404 || status === 405 || (status === 403 && resp.code === SCOPE_CODE);
  }

  /**
   * 一次请求失败该给用户看哪句（页面 toast / 字幕面板 / 侧边栏 / 制卡共用的唯一判据）。
   * @param {{status?: number, code?: string, connection?: object}|null} resp background 的失败回包
   * @returns {{text: string, settings: boolean}|null} settings = 解法在扩展设置页（提示可点直达）；
   *   null = 诊断没说出原因（没带诊断，或服务明明在、这次失败另有缘由），由调用方给自己的说明
   */
  function failure(resp) {
    var c = resp && resp.connection;
    if (!c) return null;
    var target = targetOf(c);
    var remote = target !== targets.auto;
    var status = Number(resp.status) || 0;
    var say = function (key, params, settings) { return { text: tr(key, params), settings: settings === true }; };
    var address = { address: c.base || '' };
    if (c.state === states.connected || c.state === states.legacy) {
      if (resp.code === SCOPE_CODE || (target === targets.server && endpointMissing(resp))) {
        return say('conn_feature_unavailable_server');
      }
      if (status >= 500) {
        return say(target === targets.server ? 'conn_server_error' : 'conn_app_error', { status: status });
      }
      return null;
    }
    if (c.state === states.yomitanConflict) return say('conn_yomitan_conflict', { port: c.port || 19633 });
    if (c.state === states.unauthorized) {
      return say(target === targets.server ? 'conn_unauthorized_server'
        : remote ? 'conn_unauthorized_manual' : 'conn_unauthorized', null, true);
    }
    if (c.state === states.forbidden) {
      return target === targets.server || c.reason === forbiddenReasons.scope
        ? say('conn_unauthorized_server', null, true) : say('conn_forbidden');
    }
    if (c.state === states.wrongService) {
      return remote ? say('conn_wrong_service_remote', address, true) : say('conn_wrong_service', null, true);
    }
    if (c.state === states.invalidAddress) return say('conn_invalid_address', null, true);
    if (c.state === states.noResponse) {
      return remote ? say('conn_no_response_remote', address, true) : say('conn_no_response');
    }
    if (remote) return say(isHttps(c.base) ? 'conn_offline_https' : 'conn_offline_remote', address, true);
    return say('conn_api_off');
  }

  /**
   * 自带「请打开 Fushi」类说明的功能（收藏 / 对轴 / 查字幕……）用：连的不是本机 app 时才换成诊断出的原因。
   * @param {object|null} resp background 的失败回包
   * @param {string} fallback 该功能对本机 app 的说明
   * @returns {string}
   */
  function remoteFailureText(resp, fallback) {
    var c = resp && resp.connection;
    var f = c && targetOf(c) !== targets.auto ? failure(resp) : null;
    return f ? f.text : fallback;
  }

  return {
    states: states, classify: classify, copy: copy, autoConfigFixable: autoConfigFixable,
    targets: targets, targetOf: targetOf, hostKindOf: hostKindOf, addressErrorText: addressErrorText,
    endpointMissing: endpointMissing, failure: failure, remoteFailureText: remoteFailureText,
    forbiddenReasons: forbiddenReasons, forbiddenReason: forbiddenReason,
  };
});

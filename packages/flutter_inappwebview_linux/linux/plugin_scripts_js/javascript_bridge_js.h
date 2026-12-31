#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../types/plugin_script.h"
#include "../utils/string.h"

namespace flutter_inappwebview_plugin {

// Forward declaration to avoid circular dependency
class WindowIdJS;

/**
 * JavaScript bridge for communication between web content and native code.
 *
 * This implementation matches iOS JavaScriptBridgeJS.swift for consistency.
 * It uses webkit.messageHandlers to communicate with native code and includes
 * support for multi-window scenarios via _windowId.
 */
class JavaScriptBridgeJS {
 public:
  static void set_JAVASCRIPT_BRIDGE_NAME(const std::string& bridgeName) {
    _JAVASCRIPT_BRIDGE_NAME = bridgeName;
  }

  static std::string get_JAVASCRIPT_BRIDGE_NAME() { return _JAVASCRIPT_BRIDGE_NAME; }

  inline static const std::string JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME =
      "IN_APP_WEBVIEW_JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT";

  inline static const std::string VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET =
      "$IN_APP_WEBVIEW_JAVASCRIPT_BRIDGE_BRIDGE_SECRET";

  /**
   * Returns the JavaScript variable name for the window ID.
   * Match iOS WindowIdJS: "window._flutter_inappwebview_windowId"
   */
  static std::string WINDOW_ID_VARIABLE_JS_SOURCE() {
    return "window._" + get_JAVASCRIPT_BRIDGE_NAME() + "_windowId";
  }

  /**
   * JavaScript source code for the bridge.
   * This code sets up window.flutter_inappwebview.callHandler() function
   * which communicates with native code via webkit.messageHandlers.
   *
   * Matches iOS JavaScriptBridgeJS.JAVASCRIPT_BRIDGE_JS_SOURCE()
   *
   * Fushi closure-safe callHandler (UPSTREAM.md): strict mode, and every
   * primitive a call touches (Function.prototype.call/bind, Object.create,
   * Promise.prototype.then, the callHandler message handler's postMessage) is
   * captured when this script runs, before any page script. A callHandler
   * reference captured at parse time therefore sends the handler name, the
   * arguments, the bridge secret and the lock token without any
   * page-reachable lookup (null-prototype message body, element-wise argument
   * serialization by _fushiArgsJson).
   *
   * Fushi: native always replies with JSON TEXT, parsed here (_fushiReply).
   * WebKit 2.52 loses every property value of an object handed to
   * webkit_script_message_reply_return_value (the page gets the keys with
   * undefined values), so objects must never cross that boundary.
   */
  static std::string JAVASCRIPT_BRIDGE_JS_SOURCE() {
    return R"JS(
window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS( = {};
window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(._webMessageChannels = {};
(function(window) {
  'use strict';
  var bridgeSecret = ')JS" +
           VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET + R"JS(';
  var _call = Function.prototype.call;
  var _bind = Function.prototype.bind;
  var _uncurry = _bind.call(_bind, _call);
  var _invoke = _uncurry(_call);
  var _hasOwn = _uncurry(Object.prototype.hasOwnProperty);
  var _create = Object.create;
  var _defineProperty = Object.defineProperty;
  var _getPrototypeOf = Object.getPrototypeOf;
  var _getOwnPropertyDescriptor = Object.getOwnPropertyDescriptor;
  var _keys = Object.keys;
  var _isArray = Array.isArray;
  var _jsonStringify = JSON.stringify;
  var _jsonParse = JSON.parse;
  var _TypeError = TypeError;
  var _Promise = Promise;
  var _ObjectPrototype = Object.prototype;
  var _DatePrototype = Date.prototype;
  var _dateGetTime = _uncurry(Date.prototype.getTime);
  var _dateToISOString = _uncurry(Date.prototype.toISOString);
  var _numberValueOf = _uncurry(Number.prototype.valueOf);
  var _stringValueOf = _uncurry(String.prototype.valueOf);
  var _booleanValueOf = _uncurry(Boolean.prototype.valueOf);
  var _bigIntValueOf = typeof BigInt === 'function' ? _uncurry(BigInt.prototype.valueOf) : null;
  var _setTimeout = _bind.call(window.setTimeout, window);
  var _fushiIntrinsics = [_ObjectPrototype, Array.prototype, Function.prototype, Boolean.prototype, Number.prototype, String.prototype, Symbol.prototype, _DatePrototype, RegExp.prototype, Error.prototype, Map.prototype, Set.prototype, WeakMap.prototype, WeakSet.prototype, Promise.prototype, ArrayBuffer.prototype, DataView.prototype, _getPrototypeOf(Uint8Array.prototype), Int8Array.prototype, Uint8Array.prototype, Uint8ClampedArray.prototype, Int16Array.prototype, Uint16Array.prototype, Int32Array.prototype, Uint32Array.prototype, Float32Array.prototype, Float64Array.prototype, typeof BigInt === 'function' ? BigInt.prototype : _ObjectPrototype];
  var _fushiDateToJSON = function(key) {
    var time = _dateGetTime(this);
    return time - time === 0 ? _dateToISOString(this) : null;
  };
  function _fushiToJSON(value) {
    var level = value;
    while (level !== null) {
      for (var i = 0; i < _fushiIntrinsics.length; i++) {
        if (_fushiIntrinsics[i] === level) {
          return level === _DatePrototype ? _fushiDateToJSON : undefined;
        }
      }
      var desc = _getOwnPropertyDescriptor(level, 'toJSON');
      if (desc !== undefined) {
        if (_hasOwn(desc, 'value')) {
          return desc.value;
        }
        return desc.get === undefined ? undefined : _invoke(desc.get, value);
      }
      level = _getPrototypeOf(level);
    }
    return undefined;
  }
  function _fushiUnwrap(value) {
    try { return _numberValueOf(value); } catch (e) {}
    try { return _stringValueOf(value); } catch (e) {}
    try { return _booleanValueOf(value); } catch (e) {}
    if (_bigIntValueOf !== null) {
      try { return _bigIntValueOf(value); } catch (e) {}
    }
    return value;
  }
  function _fushiJson(value, key, stack) {
    if (value !== null && (typeof value === 'object' || typeof value === 'function')) {
      var toJSON = _fushiToJSON(value);
      if (typeof toJSON === 'function') {
        value = _invoke(toJSON, value, key);
      }
    }
    if (value !== null && typeof value === 'object' && !_isArray(value)) {
      var proto = _getPrototypeOf(value);
      if (proto !== _ObjectPrototype && proto !== null) {
        value = _fushiUnwrap(value);
      }
    }
    if (value === null) {
      return 'null';
    }
    var type = typeof value;
    if (type === 'boolean') {
      return value ? 'true' : 'false';
    }
    if (type === 'string' || type === 'number') {
      return _jsonStringify(value);
    }
    if (type === 'bigint') {
      throw new _TypeError('Do not know how to serialize a BigInt');
    }
    if (type !== 'object') {
      return undefined;
    }
    var depth = stack.depth;
    for (var i = 0; i < depth; i++) {
      if (stack[i] === value) {
        throw new _TypeError('Converting circular structure to JSON');
      }
    }
    stack[depth] = value;
    stack.depth = depth + 1;
    var out;
    if (_isArray(value)) {
      out = '[';
      var length = value.length;
      for (var j = 0; j < length; j++) {
        var item = _fushiJson(_hasOwn(value, j) ? value[j] : undefined, '' + j, stack);
        out += (j === 0 ? '' : ',') + (item === undefined ? 'null' : item);
      }
      out += ']';
    } else {
      out = '{';
      var keys = _keys(value);
      var first = true;
      for (var k = 0; k < keys.length; k++) {
        var name = keys[k];
        var member = _fushiJson(_hasOwn(value, name) ? value[name] : undefined, name, stack);
        if (member !== undefined) {
          out += (first ? '' : ',') + _jsonStringify(name) + ':' + member;
          first = false;
        }
      }
      out += '}';
    }
    stack.depth = depth;
    return out;
  }
  function _fushiArgsJson(args) {
    var stack = _create(null);
    stack.depth = 0;
    var out = '[';
    for (var i = 1; i < args.length; i++) {
      var item = _fushiJson(args[i], '' + (i - 1), stack);
      out += (i === 1 ? '' : ',') + (item === undefined ? 'null' : item);
    }
    return out + ']';
  }
  function _fushiResolved(value) {
    return new _Promise(function(resolve) { resolve(value); });
  }
  var _postMessage;
  var _promiseThen = _uncurry(Promise.prototype.then);
  // Fushi bridge lock token (docs/specs/2026-10-23-dictionary-script-sandbox.md).
  // Lives only in this closure, never on window, so other frames (sandboxed
  // dictionary iframes have an opaque origin) cannot read it.
  var _fushiBridgeToken = null;

  try {
    var _UserMessageHandler = window.webkit.messageHandlers['callHandler'];
    _postMessage = _bind.call(_UserMessageHandler.postMessage, _UserMessageHandler);
  } catch (_) { return; }

  // then() on a promise native made. An own `constructor` of undefined makes
  // then() use the intrinsic Promise instead of reading
  // Promise.prototype.constructor / Symbol.species, which a page script could
  // hook to receive the reply promise.
  function _fushiThen(promise, onFulfilled) {
    var noSpecies = _create(null);
    noSpecies.value = undefined;
    _defineProperty(promise, 'constructor', noSpecies);
    return _promiseThen(promise, onFulfilled);
  }
  // Native replies are always JSON text (ResolveInternalHandlerWithReply).
  function _fushiReply(json) {
    return _jsonParse(json);
  }

  // Every JS->native call goes through here so the lock token is always attached.
  function _fushiPostToNative(handlerName, argsJson) {
    var body = _create(null);
    body['handlerName'] = handlerName;
    body['_bridgeSecret'] = bridgeSecret;
    body['args'] = argsJson;
    body['_windowId'] = )JS" +
           WINDOW_ID_VARIABLE_JS_SOURCE() + R"JS(;
    body['_isMainFrame'] = (window.top === window);
    body['_fushiBridgeToken'] = _fushiBridgeToken;
    return _fushiThen(_postMessage(body), _fushiReply);
  }

  window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(.callHandler = function() {
    var handlerName = arguments[0];
    if (handlerName === '_fushiLockBridge') {
      // Intercepted by the bridge: native answers with the new token (or false
      // when already locked / not the top frame). Resolve with the dedicated
      // value only on success; anything else means "not locked".
      return _fushiThen(_fushiPostToNative('_fushiLockBridge', '[]'), function(token) {
        if (_fushiBridgeToken === null && typeof token === 'string' && token.length >= 32) {
          _fushiBridgeToken = token;
          return 'fushi-bridge-locked-v1';
        }
        return false;
      });
    }
    // Use with_reply API - postMessage returns a Promise for the JSON reply
    return _fushiPostToNative(handlerName, _fushiArgsJson(arguments));
  };
})(window);
)JS";
  }

  /**
   * JavaScript to dispatch the platform ready event.
   */
  static std::string PLATFORM_READY_JS_SOURCE() {
    return R"JS(
(function() {
  if ((window.top == null || window.top === window) && 
      window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS( != null && 
      window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(._platformReady == null) {
    window.dispatchEvent(new Event('flutterInAppWebViewPlatformReady'));
    window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(._platformReady = true;
  }
})();
)JS";
  }

  /**
   * Creates a PluginScript for the JavaScript bridge.
   */
  static std::unique_ptr<PluginScript> JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT(
      const std::string& expectedBridgeSecret,
      const std::optional<std::vector<std::string>>& allowedOriginRules, bool forMainFrameOnly) {
    std::string source = JAVASCRIPT_BRIDGE_JS_SOURCE();
    // Replace the placeholder with the actual secret
    size_t pos = source.find(VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET);
    if (pos != std::string::npos) {
      source.replace(pos, VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET.length(), expectedBridgeSecret);
    }

    return std::make_unique<PluginScript>(
        JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME, source,
        UserScriptInjectionTime::atDocumentStart, forMainFrameOnly, allowedOriginRules,
        nullptr,                                 // contentWorld
        true,                                    // requiredInAllContentWorlds
        std::vector<std::string>{"callHandler"}  // messageHandlerNames
    );
  }

 private:
  inline static std::string _JAVASCRIPT_BRIDGE_NAME = "flutter_inappwebview";
};

}  // namespace flutter_inappwebview_plugin

#endif  // FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_

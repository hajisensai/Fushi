#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_

#include <memory>
#include <string>

#include "../types/plugin_script.h"

namespace flutter_inappwebview_plugin
{
  const std::string JAVASCRIPT_BRIDGE_NAME = "flutter_inappwebview";

  // Fushi bridge lock (docs/specs/2026-10-23-dictionary-script-sandbox.md).
  // The page asks for a lock with callHandler('_fushiLockBridge'); the request
  // is handled HERE (never dispatched to an app handler). Native answers with a
  // random token through _fushiLockResult; the token lives only in this
  // closure, and every later JS->native message carries it. Until the lock
  // reply arrives, other callHandler posts are queued so they are sent WITH the
  // token (native starts rejecting tokenless messages as soon as it locked).
  const std::string FUSHI_BRIDGE_LOCK_HANDLER_NAME = "_fushiLockBridge";
  const std::string FUSHI_BRIDGE_LOCKED_VALUE = "fushi-bridge-locked-v1";

  // Fushi closure-safe callHandler (PATCHES.md): strict mode, and every
  // primitive a call touches (Function.prototype.call/bind, JSON.stringify,
  // Object.create, setTimeout, Promise, chrome.webview.postMessage) is captured
  // when this script runs, before any page script. A callHandler reference the
  // app captured at parse time therefore sends the handler name, the arguments
  // and the lock token without any page-reachable lookup: the message objects
  // have a null prototype (no Object.prototype setters / toJSON), the
  // arguments are serialized element-wise by _fushiArgsJson (no
  // Array.prototype / toJSON hooks), and internal dispatch only calls closure
  // functions. The reply path (bridge[id].resolve, _fushiLockResult) stays
  // page-reachable, as upstream.
  const std::string JAVASCRIPT_BRIDGE_JS_SOURCE = "window." + JAVASCRIPT_BRIDGE_NAME + " = {}; (function(bridge) {" + R"JS(
    'use strict';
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
    var _fushiPost = null;
    try {
      var _fushiWebView = window.chrome.webview;
      _fushiPost = _bind.call(_fushiWebView.postMessage, _fushiWebView);
    } catch (e) {
      _fushiPost = null;
    }
    var _fushiBridgeToken = null;
    // 0 = unlocked, 1 = lock request in flight, 2 = locked, 3 = lock refused.
    var _fushiLockState = 0;
    var _fushiLockId = null;
    var _fushiLockResolve = null;
    var _fushiQueue = _create(null);
    var _fushiQueueLength = 0;
    // The only place that posts to native, through the postMessage captured
    // above (a frame without chrome.webview throws, as upstream did).
    function _fushiPostMessage(name, body) {
      if (_fushiPost === null) {
        throw new _TypeError('window.chrome.webview.postMessage is not available');
      }
      var message = _create(null);
      message['name'] = name;
      message['body'] = body;
      _fushiPost(message);
    }
    // Single JS->native entry point: always attaches the lock token once held.
    function _fushiPostCallHandler(handlerName, callHandlerID, argsJson) {
      var body = _create(null);
      body['handlerName'] = handlerName;
      body['_callHandlerID'] = callHandlerID;
      body['args'] = argsJson;
      if (_fushiBridgeToken !== null) {
        body['_fushiBridgeToken'] = _fushiBridgeToken;
      }
      _fushiPostMessage('callHandler', body);
    }
    function _fushiFinishLock(token) {
      if (typeof token === 'string' && token.length >= 32) {
        _fushiBridgeToken = token;
        _fushiLockState = 2;
      } else {
        _fushiLockState = 3;
      }
      var resolve = _fushiLockResolve;
      _fushiLockResolve = null;
      _fushiLockId = null;
      var queued = _fushiQueue;
      var queuedLength = _fushiQueueLength;
      _fushiQueue = _create(null);
      _fushiQueueLength = 0;
      for (var i = 0; i < queuedLength; i++) {
        try {
          _fushiPostCallHandler(queued[i][0], queued[i][1], queued[i][2]);
        } catch (e) {}
      }
      if (resolve) {
        resolve(_fushiLockState === 2 ? ')JS" + FUSHI_BRIDGE_LOCKED_VALUE + R"JS(' : false);
      }
    }
    bridge.callHandler = function() {
      var handlerName = arguments[0];
      var _callHandlerID = _setTimeout(function() {});
      if (handlerName === ')JS" + FUSHI_BRIDGE_LOCK_HANDLER_NAME + R"JS(') {
        var isTop = false;
        try { isTop = (window.top === window); } catch (e) { isTop = false; }
        if (!isTop || _fushiLockState !== 0) {
          return _fushiResolved(false);
        }
        _fushiLockState = 1;
        _fushiLockId = _callHandlerID;
        return new _Promise(function(resolve) {
          _fushiLockResolve = resolve;
          try {
            var lockBody = _create(null);
            lockBody['_callHandlerID'] = _callHandlerID;
            _fushiPostMessage(')JS" + FUSHI_BRIDGE_LOCK_HANDLER_NAME + R"JS(', lockBody);
          } catch (e) {
            _fushiFinishLock(null);
          }
        });
      }
      var argsJson = _fushiArgsJson(arguments);
      var promise = new _Promise(function(resolve, reject) {
        bridge[_callHandlerID] = { resolve: resolve, reject: reject };
      });
      if (_fushiLockState === 1) {
        _fushiQueue[_fushiQueueLength++] = [handlerName, _callHandlerID, argsJson];
      } else {
        _fushiPostCallHandler(handlerName, _callHandlerID, argsJson);
      }
      return promise;
    };
    // Native (in_app_webview.cpp handleBridgeLockRequest) calls this in the top
    // document with the token, or false when the lock was refused.
    bridge._fushiLockResult = function(callHandlerID, token) {
      if (_fushiLockState !== 1 || callHandlerID !== _fushiLockId) {
        return;
      }
      _fushiFinishLock(token);
    };
  )JS" + "})(window." + JAVASCRIPT_BRIDGE_NAME + ");";
  const std::string JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME = "IN_APP_WEBVIEW_JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT";
  const std::string PLATFORM_READY_JS_SOURCE = "(function() { \
     if ((window.top == null || window.top === window) && window." + JAVASCRIPT_BRIDGE_NAME + " != null && window." + JAVASCRIPT_BRIDGE_NAME + "._platformReady == null) { \
       window.dispatchEvent(new Event('flutterInAppWebViewPlatformReady')); \
       window." + JAVASCRIPT_BRIDGE_NAME + "._platformReady = true; \
     } \
   })();";

  std::unique_ptr<PluginScript> createJavaScriptBridgePluginScript();
}

#endif //FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_

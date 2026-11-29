//
//  javaScriptBridgeJS.swift
//  flutter_inappwebview
//
//  Created by Lorenzo Pichilli on 16/02/21.
//

import Foundation

let JAVASCRIPT_BRIDGE_NAME = "flutter_inappwebview"
let JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME = "IN_APP_WEBVIEW_JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT"
// Fushi bridge lock request name; intercepted by the bridge script and InAppWebView.
let FUSHI_LOCK_BRIDGE_HANDLER_NAME = "_fushiLockBridge"

let JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT = PluginScript(
    groupName: JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME,
    source: JAVASCRIPT_BRIDGE_JS_SOURCE,
    injectionTime: .atDocumentStart,
    forMainFrameOnly: false,
    requiredInAllContentWorlds: true,
    messageHandlerNames: ["callHandler"])

// Fushi closure-safe callHandler (PATCHES.md): strict mode, and every primitive
// a call touches (Function.prototype.call/bind, Object.create, setTimeout,
// Promise, the callHandler message handler's postMessage) is captured when
// this script runs, before any page script. A callHandler reference the app
// captured at parse time therefore sends the handler name, the arguments and
// the lock token without any page-reachable lookup: null-prototype message
// bodies, element-wise argument serialization (_fushiArgsJson), and the
// original postMessage bound to the callHandler handler (not the prototype
// method, which page scripts can replace). The reply path
// (window.flutter_inappwebview[id].resolve, evaluated by native) stays
// page-reachable, as upstream.
let JAVASCRIPT_BRIDGE_JS_SOURCE = """
window.\(JAVASCRIPT_BRIDGE_NAME) = {};
\(WEB_MESSAGE_CHANNELS_VARIABLE_NAME) = {};
(function() {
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
    // Fushi bridge lock (docs/specs/2026-10-23-dictionary-script-sandbox.md).
    // The token lives only in this closure, never on window: sandboxed dictionary
    // iframes (opaque origin) cannot read it, so once the page has locked the
    // bridge their messages are dropped natively.
    var _fushiBridgeToken = null;
    var _fushiTokenAttached = false;
    var _fushiPostCallHandler = null;
    try {
        // Every plugin script posts through window.webkit.messageHandlers[...]
        // (callHandler, console, find, web message ports/listeners, ...). Wrap
        // the shared prototype once so all of them carry the token in this frame.
        var _callHandlerHandler = window.webkit.messageHandlers['callHandler'];
        var _handlerProto = Object.getPrototypeOf(window.webkit.messageHandlers['callHandler']);
        var _originalPostMessage = _handlerProto.postMessage;
        var _postMessage = _uncurry(_originalPostMessage);
        _fushiPostCallHandler = _bind.call(_originalPostMessage, _callHandlerHandler);
        _handlerProto.postMessage = function(body) {
            if (_fushiBridgeToken !== null && body !== null && typeof body === 'object') {
                var tokenBody = _create(null);
                for (var key in body) {
                    if (_hasOwn(body, key)) {
                        tokenBody[key] = body[key];
                    }
                }
                tokenBody['_fushiBridgeToken'] = _fushiBridgeToken;
                body = tokenBody;
            }
            return _postMessage(this, body);
        };
        _fushiTokenAttached = true;
    } catch (_) {}
    window.\(JAVASCRIPT_BRIDGE_NAME).callHandler = function() {
        var _windowId = \(WINDOW_ID_VARIABLE_JS_SOURCE);
        var _handlerName = arguments[0];
        if (_handlerName === '_fushiLockBridge' && !_fushiTokenAttached) {
            // Cannot attach the token to every call here: refuse to lock rather
            // than lock and break (or half-protect) the page.
            return _fushiResolved(false);
        }
        var _callHandlerID = _setTimeout(function(){});
        var _body = _create(null);
        _body['handlerName'] = _handlerName;
        _body['_callHandlerID'] = _callHandlerID;
        _body['args'] = _fushiArgsJson(arguments);
        _body['_windowId'] = _windowId;
        if (_fushiBridgeToken !== null) {
            _body['_fushiBridgeToken'] = _fushiBridgeToken;
        }
        if (_fushiPostCallHandler !== null) {
            _fushiPostCallHandler(_body);
        } else {
            // Capture failed (no message handler at injection): upstream path.
            window.webkit.messageHandlers['callHandler'].postMessage(_body);
        }
        if (_handlerName === '_fushiLockBridge') {
            // Native answers with the new token, or false when already locked.
            // Resolve with the dedicated value only on success. The reply is
            // taken directly (no then(), whose species lookup is page-reachable).
            return new _Promise(function(resolve, reject) {
                window.\(JAVASCRIPT_BRIDGE_NAME)[_callHandlerID] = {resolve: function(token) {
                    if (_fushiBridgeToken === null && typeof token === 'string' && token.length >= 32) {
                        _fushiBridgeToken = token;
                        resolve('fushi-bridge-locked-v1');
                        return;
                    }
                    resolve(false);
                }, reject: reject};
            });
        }
        return new _Promise(function(resolve, reject) {
            window.\(JAVASCRIPT_BRIDGE_NAME)[_callHandlerID] = {resolve: resolve, reject: reject};
        });
    };
})();
\(WEB_MESSAGE_LISTENER_JS_SOURCE)
\(UTIL_JS_SOURCE)
"""

let PLATFORM_READY_JS_SOURCE = "window.dispatchEvent(new Event('flutterInAppWebViewPlatformReady'));";

let JAVASCRIPT_UTIL_VAR_NAME = "window.\(JAVASCRIPT_BRIDGE_NAME)._Util"

/*
 https://github.com/github/fetch/blob/master/fetch.js
 */
let UTIL_JS_SOURCE = """
\(JAVASCRIPT_UTIL_VAR_NAME) = {
    support: {
        searchParams: 'URLSearchParams' in window,
        iterable: 'Symbol' in window && 'iterator' in Symbol,
        blob:
            'FileReader' in window &&
            'Blob' in window &&
            (function() {
              try {
                new Blob();
                return true;
              } catch (e) {
                return false;
              }
            })(),
        formData: 'FormData' in window,
        arrayBuffer: 'ArrayBuffer' in window
    },
    isDataView: function(obj) {
        return obj && DataView.prototype.isPrototypeOf(obj);
    },
    fileReaderReady: function(reader) {
          return new Promise(function(resolve, reject) {
                reader.onload = function() {
                    resolve(reader.result);
                };
                reader.onerror = function() {
                    reject(reader.error);
                };
          });
    },
    readBlobAsArrayBuffer: function(blob) {
        var reader = new FileReader();
        var promise = \(JAVASCRIPT_UTIL_VAR_NAME).fileReaderReady(reader);
        reader.readAsArrayBuffer(blob);
        return promise;
    },
    convertBodyToArrayBuffer: function(body) {
        var viewClasses = [
            '[object Int8Array]',
            '[object Uint8Array]',
            '[object Uint8ClampedArray]',
            '[object Int16Array]',
            '[object Uint16Array]',
            '[object Int32Array]',
            '[object Uint32Array]',
            '[object Float32Array]',
            '[object Float64Array]'
        ];
        var isArrayBufferView = null;
        if (\(JAVASCRIPT_UTIL_VAR_NAME).support.arrayBuffer) {
            isArrayBufferView =
                ArrayBuffer.isView ||
                function(obj) {
                    return obj && viewClasses.indexOf(Object.prototype.toString.call(obj)) > -1;
                };
        }

        var bodyUsed = false;

        this._bodyInit = body;
        if (!body) {
            this._bodyText = '';
        } else if (typeof body === 'string') {
            this._bodyText = body;
        } else if (\(JAVASCRIPT_UTIL_VAR_NAME).support.blob && Blob.prototype.isPrototypeOf(body)) {
            this._bodyBlob = body;
        } else if (\(JAVASCRIPT_UTIL_VAR_NAME).support.formData && FormData.prototype.isPrototypeOf(body)) {
            this._bodyFormData = body;
        } else if (\(JAVASCRIPT_UTIL_VAR_NAME).support.searchParams && URLSearchParams.prototype.isPrototypeOf(body)) {
            this._bodyText = body.toString();
        } else if (\(JAVASCRIPT_UTIL_VAR_NAME).support.arrayBuffer && \(JAVASCRIPT_UTIL_VAR_NAME).support.blob && \(JAVASCRIPT_UTIL_VAR_NAME).isDataView(body)) {
            this._bodyArrayBuffer = bufferClone(body.buffer);
            this._bodyInit = new Blob([this._bodyArrayBuffer]);
        } else if (\(JAVASCRIPT_UTIL_VAR_NAME).support.arrayBuffer && (ArrayBuffer.prototype.isPrototypeOf(body) || isArrayBufferView(body))) {
            this._bodyArrayBuffer = bufferClone(body);
        } else {
            this._bodyText = body = Object.prototype.toString.call(body);
        }

        this.blob = function () {
            if (bodyUsed) {
                return Promise.reject(new TypeError('Already read'));
            }
            bodyUsed = true;
            if (this._bodyBlob) {
                return Promise.resolve(this._bodyBlob);
            } else if (this._bodyArrayBuffer) {
                return Promise.resolve(new Blob([this._bodyArrayBuffer]));
            } else if (this._bodyFormData) {
                throw new Error('could not read FormData body as blob');
            } else {
                return Promise.resolve(new Blob([this._bodyText]));
            }
        };

        if (this._bodyArrayBuffer) {
            if (bodyUsed) {
                return Promise.reject(new TypeError('Already read'));
            }
            bodyUsed = true;
            if (ArrayBuffer.isView(this._bodyArrayBuffer)) {
                return Promise.resolve(
                  this._bodyArrayBuffer.buffer.slice(
                    this._bodyArrayBuffer.byteOffset,
                    this._bodyArrayBuffer.byteOffset + this._bodyArrayBuffer.byteLength
                  )
                );
            } else {
                return Promise.resolve(this._bodyArrayBuffer);
            }
        }
        return this.blob().then(\(JAVASCRIPT_UTIL_VAR_NAME).readBlobAsArrayBuffer);
    },
    isString: function(variable) {
        return typeof variable === 'string' || variable instanceof String;
    },
    convertBodyRequest: function(body) {
        if (body == null) {
            return new Promise((resolve, reject) => resolve(null));
        }
        if (\(JAVASCRIPT_UTIL_VAR_NAME).isString(body) || (\(JAVASCRIPT_UTIL_VAR_NAME).support.searchParams && body instanceof URLSearchParams)) {
            return new Promise((resolve, reject) => resolve(body.toString()));
        }
        if (window.Response != null) {
            return new Response(body).arrayBuffer().then(function(arrayBuffer) {
                return Array.from(new Uint8Array(arrayBuffer));
            });
        }
        return \(JAVASCRIPT_UTIL_VAR_NAME).convertBodyToArrayBuffer(body).then(function(arrayBuffer) {
            return Array.from(new Uint8Array(arrayBuffer));
        });
    },
    arrayBufferToString: function(arrayBuffer) {
        var uint8Array = new Uint8Array(arrayBuffer);
        return uint8Array.reduce(function(acc, i) { return acc += String.fromCharCode.apply(null, [i]); }, '');
    },
    isBodyFormData: function(bodyString) {
        return bodyString.indexOf('------WebKitFormBoundary') >= 0;
    },
    getFormDataContentType: function(bodyString) {
        var boundary = bodyString.substr(2, 40);
        return 'multipart/form-data; boundary=' + boundary;
    },
    convertHeadersToJson: function(headers) {
        var headersObj = {};
        for (var header of headers.keys()) {
          var value = headers.get(header);
          headersObj[header] = value;
        }
        return headersObj;
    },
    convertJsonToHeaders: function(headersJson) {
        return new Headers(headersJson);
    },
    convertCredentialsToJson: function(credentials) {
        var credentialsObj = {};
        if (window.FederatedCredential != null && credentials instanceof FederatedCredential) {
          credentialsObj.type = credentials.type;
          credentialsObj.id = credentials.id;
          credentialsObj.name = credentials.name;
          credentialsObj.protocol = credentials.protocol;
          credentialsObj.provider = credentials.provider;
          credentialsObj.iconURL = credentials.iconURL;
        } else if (window.PasswordCredential != null && credentials instanceof PasswordCredential) {
          credentialsObj.type = credentials.type;
          credentialsObj.id = credentials.id;
          credentialsObj.name = credentials.name;
          credentialsObj.password = credentials.password;
          credentialsObj.iconURL = credentials.iconURL;
        } else {
          credentialsObj.type = 'default';
          credentialsObj.value = credentials;
        }
        return credentialsObj;
    },
    convertJsonToCredential: function(credentialsJson) {
        var credentials;
        if (window.FederatedCredential != null && credentialsJson.type === 'federated') {
          credentials = new FederatedCredential({
            id: credentialsJson.id,
            name: credentialsJson.name,
            protocol: credentialsJson.protocol,
            provider: credentialsJson.provider,
            iconURL: credentialsJson.iconURL
          });
        } else if (window.PasswordCredential != null && credentialsJson.type === 'password') {
          credentials = new PasswordCredential({
            id: credentialsJson.id,
            name: credentialsJson.name,
            password: credentialsJson.password,
            iconURL: credentialsJson.iconURL
          });
        } else {
          credentials = credentialsJson.value == null ? undefined : credentialsJson.value;
        }
        return credentials;
    }
};
"""

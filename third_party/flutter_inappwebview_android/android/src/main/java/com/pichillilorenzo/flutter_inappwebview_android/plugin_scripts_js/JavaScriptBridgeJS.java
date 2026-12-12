package com.pichillilorenzo.flutter_inappwebview_android.plugin_scripts_js;

import com.pichillilorenzo.flutter_inappwebview_android.types.PluginScript;
import com.pichillilorenzo.flutter_inappwebview_android.types.UserScriptInjectionTime;
import com.pichillilorenzo.flutter_inappwebview_android.webview.JavaScriptBridgeInterface;

public class JavaScriptBridgeJS {
  public static final String JAVASCRIPT_BRIDGE_NAME = "flutter_inappwebview";
  public static final String JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME = "IN_APP_WEBVIEW_JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT";
  public static final PluginScript JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT = new PluginScript(
          JavaScriptBridgeJS.JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME,
          JavaScriptBridgeJS.JAVASCRIPT_BRIDGE_JS_SOURCE,
          UserScriptInjectionTime.AT_DOCUMENT_START,
          null,
          true,
          null
  );

  public static final String JAVASCRIPT_UTIL_VAR_NAME = "window." + JAVASCRIPT_BRIDGE_NAME + "._Util";
  public static final String WEB_MESSAGE_CHANNELS_VARIABLE_NAME = "window." + JAVASCRIPT_BRIDGE_NAME + "._webMessageChannels";

  public static final String UTIL_JS_SOURCE = JAVASCRIPT_UTIL_VAR_NAME + " = {" +
          "    support: {" +
          "        searchParams: 'URLSearchParams' in window," +
          "        iterable: 'Symbol' in window && 'iterator' in Symbol," +
          "        blob:" +
          "            'FileReader' in window &&" +
          "            'Blob' in window &&" +
          "            (function() {" +
          "              try {" +
          "                new Blob();" +
          "                return true;" +
          "              } catch (e) {" +
          "                return false;" +
          "              }" +
          "            })()," +
          "        formData: 'FormData' in window," +
          "        arrayBuffer: 'ArrayBuffer' in window" +
          "    }," +
          "    isDataView: function(obj) {" +
          "        return obj && DataView.prototype.isPrototypeOf(obj);" +
          "    }," +
          "    fileReaderReady: function(reader) {" +
          "          return new Promise(function(resolve, reject) {" +
          "                reader.onload = function() {" +
          "                    resolve(reader.result);" +
          "                };" +
          "                reader.onerror = function() {" +
          "                    reject(reader.error);" +
          "                };" +
          "          });" +
          "    }," +
          "    readBlobAsArrayBuffer: function(blob) {" +
          "        var reader = new FileReader();" +
          "        var promise = " + JAVASCRIPT_UTIL_VAR_NAME + ".fileReaderReady(reader);" +
          "        reader.readAsArrayBuffer(blob);" +
          "        return promise;" +
          "    }," +
          "    convertBodyToArrayBuffer: function(body) {" +
          "        var viewClasses = [" +
          "            '[object Int8Array]'," +
          "            '[object Uint8Array]'," +
          "            '[object Uint8ClampedArray]'," +
          "            '[object Int16Array]'," +
          "            '[object Uint16Array]'," +
          "            '[object Int32Array]'," +
          "            '[object Uint32Array]'," +
          "            '[object Float32Array]'," +
          "            '[object Float64Array]'" +
          "        ];" +
          "        var isArrayBufferView = null;" +
          "        if (" + JAVASCRIPT_UTIL_VAR_NAME + ".support.arrayBuffer) {" +
          "            isArrayBufferView =" +
          "                ArrayBuffer.isView ||" +
          "                function(obj) {" +
          "                    return obj && viewClasses.indexOf(Object.prototype.toString.call(obj)) > -1;" +
          "                };" +
          "        }" +
          "        var bodyUsed = false;" +
          "        this._bodyInit = body;" +
          "        if (!body) {" +
          "            this._bodyText = '';" +
          "        } else if (typeof body === 'string') {" +
          "            this._bodyText = body;" +
          "        } else if (" + JAVASCRIPT_UTIL_VAR_NAME + ".support.blob && Blob.prototype.isPrototypeOf(body)) {" +
          "            this._bodyBlob = body;" +
          "        } else if (" + JAVASCRIPT_UTIL_VAR_NAME + ".support.formData && FormData.prototype.isPrototypeOf(body)) {" +
          "            this._bodyFormData = body;" +
          "        } else if (" + JAVASCRIPT_UTIL_VAR_NAME + ".support.searchParams && URLSearchParams.prototype.isPrototypeOf(body)) {" +
          "            this._bodyText = body.toString();" +
          "        } else if (" + JAVASCRIPT_UTIL_VAR_NAME + ".support.arrayBuffer && " + JAVASCRIPT_UTIL_VAR_NAME + ".support.blob && " + JAVASCRIPT_UTIL_VAR_NAME + ".isDataView(body)) {" +
          "            this._bodyArrayBuffer = bufferClone(body.buffer);" +
          "            this._bodyInit = new Blob([this._bodyArrayBuffer]);" +
          "        } else if (" + JAVASCRIPT_UTIL_VAR_NAME + ".support.arrayBuffer && (ArrayBuffer.prototype.isPrototypeOf(body) || isArrayBufferView(body))) {" +
          "            this._bodyArrayBuffer = bufferClone(body);" +
          "        } else {" +
          "            this._bodyText = body = Object.prototype.toString.call(body);" +
          "        }" +
          "        this.blob = function () {" +
          "            if (bodyUsed) {" +
          "                return Promise.reject(new TypeError('Already read'));" +
          "            }" +
          "            bodyUsed = true;" +
          "            if (this._bodyBlob) {" +
          "                return Promise.resolve(this._bodyBlob);" +
          "            } else if (this._bodyArrayBuffer) {" +
          "                return Promise.resolve(new Blob([this._bodyArrayBuffer]));" +
          "            } else if (this._bodyFormData) {" +
          "                throw new Error('could not read FormData body as blob');" +
          "            } else {" +
          "                return Promise.resolve(new Blob([this._bodyText]));" +
          "            }" +
          "        };" +
          "        if (this._bodyArrayBuffer) {" +
          "            if (bodyUsed) {" +
          "                return Promise.reject(new TypeError('Already read'));" +
          "            }" +
          "            bodyUsed = true;" +
          "            if (ArrayBuffer.isView(this._bodyArrayBuffer)) {" +
          "                return Promise.resolve(" +
          "                  this._bodyArrayBuffer.buffer.slice(" +
          "                    this._bodyArrayBuffer.byteOffset," +
          "                    this._bodyArrayBuffer.byteOffset + this._bodyArrayBuffer.byteLength" +
          "                  )" +
          "                );" +
          "            } else {" +
          "                return Promise.resolve(this._bodyArrayBuffer);" +
          "            }" +
          "        }" +
          "        return this.blob().then(" + JAVASCRIPT_UTIL_VAR_NAME + ".readBlobAsArrayBuffer);" +
          "    }," +
          "    isString: function(variable) {" +
          "        return typeof variable === 'string' || variable instanceof String;" +
          "    }," +
          "    convertBodyRequest: function(body) {" +
          "        if (body == null) {" +
          "            return new Promise(function(resolve, reject) { resolve(null); });" +
          "        }" +
          "        if (" + JAVASCRIPT_UTIL_VAR_NAME + ".isString(body) || (" + JAVASCRIPT_UTIL_VAR_NAME + ".support.searchParams && body instanceof URLSearchParams)) {" +
          "            return new Promise(function(resolve, reject) { resolve(body.toString()); });" +
          "        }" +
          "        if (window.Response != null) {" +
          "            return new Response(body).arrayBuffer().then(function(arrayBuffer) {" +
          "                return Array.from(new Uint8Array(arrayBuffer));" +
          "            });" +
          "        }" +
          "        return " + JAVASCRIPT_UTIL_VAR_NAME + ".convertBodyToArrayBuffer(body).then(function(arrayBuffer) {" +
          "            return Array.from(new Uint8Array(arrayBuffer));" +
          "        });" +
          "    }," +
          "    arrayBufferToString: function(arrayBuffer) {" +
          "        var uint8Array = new Uint8Array(arrayBuffer);" +
          "        return uint8Array.reduce(function(acc, i) { return acc += String.fromCharCode.apply(null, [i]); }, '');" +
          "    }," +
          "    isBodyFormData: function(bodyString) {" +
          "        return bodyString.indexOf('------WebKitFormBoundary') >= 0;" +
          "    }," +
          "    getFormDataContentType: function(bodyString) {" +
          "        var boundary = bodyString.substr(2, 40);" +
          "        return 'multipart/form-data; boundary=' + boundary;" +
          "    }," +
          "    convertHeadersToJson: function(headers) {" +
          "        var headersObj = {};" +
          "        for (var header of headers.keys()) {" +
          "          var value = headers.get(header);" +
          "          headersObj[header] = value;" +
          "        }" +
          "        return headersObj;" +
          "    }," +
          "    convertJsonToHeaders: function(headersJson) {" +
          "        return new Headers(headersJson);" +
          "    }," +
          "    convertCredentialsToJson: function(credentials) {" +
          "        var credentialsObj = {};" +
          "        if (window.FederatedCredential != null && credentials instanceof FederatedCredential) {" +
          "          credentialsObj.type = credentials.type;" +
          "          credentialsObj.id = credentials.id;" +
          "          credentialsObj.name = credentials.name;" +
          "          credentialsObj.protocol = credentials.protocol;" +
          "          credentialsObj.provider = credentials.provider;" +
          "          credentialsObj.iconURL = credentials.iconURL;" +
          "        } else if (window.PasswordCredential != null && credentials instanceof PasswordCredential) {" +
          "          credentialsObj.type = credentials.type;" +
          "          credentialsObj.id = credentials.id;" +
          "          credentialsObj.name = credentials.name;" +
          "          credentialsObj.password = credentials.password;" +
          "          credentialsObj.iconURL = credentials.iconURL;" +
          "        } else {" +
          "          credentialsObj.type = 'default';" +
          "          credentialsObj.value = credentials;" +
          "        }" +
          "        return credentialsObj;" +
          "    }," +
          "    convertJsonToCredential: function(credentialsJson) {" +
          "        var credentials;" +
          "        if (window.FederatedCredential != null && credentialsJson.type === 'federated') {" +
          "          credentials = new FederatedCredential({" +
          "            id: credentialsJson.id," +
          "            name: credentialsJson.name," +
          "            protocol: credentialsJson.protocol," +
          "            provider: credentialsJson.provider," +
          "            iconURL: credentialsJson.iconURL" +
          "          });" +
          "        } else if (window.PasswordCredential != null && credentialsJson.type === 'password') {" +
          "          credentials = new PasswordCredential({" +
          "            id: credentialsJson.id," +
          "            name: credentialsJson.name," +
          "            password: credentialsJson.password," +
          "            iconURL: credentialsJson.iconURL" +
          "          });" +
          "        } else {" +
          "          credentials = credentialsJson.value == null ? undefined : credentialsJson.value;" +
          "        }" +
          "        return credentials;" +
          "    }" +
          "};";

  // Fushi patch (bridge lock, see PATCHES.md): value the lock request resolves to on success.
  public static final String FUSHI_BRIDGE_LOCKED_VALUE = "fushi-bridge-locked-v1";

  // Fushi patch (bridge lock, see PATCHES.md): the whole bridge script runs in one IIFE so the
  // bridge token lives in a closure (_fushiBridgeToken) and is never reachable from window.
  // Every JS->native call of the plugin goes through _fushiInvoke / _fushiHideContextMenuCall,
  // which attach the token once the page has locked the bridge and call the upstream 3-argument
  // _callHandler / _hideContextMenu otherwise (unlocked = upstream behaviour).
  //
  // Fushi patch (closure-safe callHandler, see PATCHES.md): the bridge IIFE is strict and
  // captures every primitive a call touches when it runs, before any page script:
  // Function.prototype.call/bind (uncurried), JSON serialization (_fushiArgsJson, element-wise,
  // no toJSON / Array.prototype hooks), Object.create, setTimeout, Promise, addEventListener,
  // the Java methods of the bridge object (bound to it, so a page script overwriting
  // flutter_inappwebview._callHandler etc. is not consulted) and, in a subframe, the top
  // frame's _fushiInvoke. callHandler dispatches to closure functions only; the public
  // _fushiInvoke / _fushiHideContextMenuCall properties stay for compatibility. If a Java method
  // cannot be captured (not a function at injection), that call falls back to the upstream
  // call-time property lookup. The reply path (flutter_inappwebview[id].resolve) stays
  // page-reachable, as upstream.
  public static final String JAVASCRIPT_BRIDGE_JS_SOURCE = "(function() {" +
          "  'use strict';" +
          "  var _call = Function.prototype.call;" +
          "  var _bind = Function.prototype.bind;" +
          "  var _uncurry = _bind.call(_bind, _call);" +
          "  var _invoke = _uncurry(_call);" +
          "  var _hasOwn = _uncurry(Object.prototype.hasOwnProperty);" +
          "  var _create = Object.create;" +
          "  var _defineProperty = Object.defineProperty;" +
          "  var _getPrototypeOf = Object.getPrototypeOf;" +
          "  var _getOwnPropertyDescriptor = Object.getOwnPropertyDescriptor;" +
          "  var _keys = Object.keys;" +
          "  var _isArray = Array.isArray;" +
          "  var _jsonStringify = JSON.stringify;" +
          "  var _TypeError = TypeError;" +
          "  var _Promise = Promise;" +
          "  var _ObjectPrototype = Object.prototype;" +
          "  var _DatePrototype = Date.prototype;" +
          "  var _dateGetTime = _uncurry(Date.prototype.getTime);" +
          "  var _dateToISOString = _uncurry(Date.prototype.toISOString);" +
          "  var _numberValueOf = _uncurry(Number.prototype.valueOf);" +
          "  var _stringValueOf = _uncurry(String.prototype.valueOf);" +
          "  var _booleanValueOf = _uncurry(Boolean.prototype.valueOf);" +
          "  var _bigIntValueOf = typeof BigInt === 'function' ? _uncurry(BigInt.prototype.valueOf) : null;" +
          "  var _setTimeout = _bind.call(window.setTimeout, window);" +
          "  var _fushiIntrinsics = [_ObjectPrototype, Array.prototype, Function.prototype, Boolean.prototype, Number.prototype, String.prototype, Symbol.prototype, _DatePrototype, RegExp.prototype, Error.prototype, Map.prototype, Set.prototype, WeakMap.prototype, WeakSet.prototype, Promise.prototype, ArrayBuffer.prototype, DataView.prototype, _getPrototypeOf(Uint8Array.prototype), Int8Array.prototype, Uint8Array.prototype, Uint8ClampedArray.prototype, Int16Array.prototype, Uint16Array.prototype, Int32Array.prototype, Uint32Array.prototype, Float32Array.prototype, Float64Array.prototype, typeof BigInt === 'function' ? BigInt.prototype : _ObjectPrototype];" +
          "  var _fushiDateToJSON = function(key) {" +
          "    var time = _dateGetTime(this);" +
          "    return time - time === 0 ? _dateToISOString(this) : null;" +
          "  };" +
          "  function _fushiToJSON(value) {" +
          "    var level = value;" +
          "    while (level !== null) {" +
          "      for (var i = 0; i < _fushiIntrinsics.length; i++) {" +
          "        if (_fushiIntrinsics[i] === level) {" +
          "          return level === _DatePrototype ? _fushiDateToJSON : undefined;" +
          "        }" +
          "      }" +
          "      var desc = _getOwnPropertyDescriptor(level, 'toJSON');" +
          "      if (desc !== undefined) {" +
          "        if (_hasOwn(desc, 'value')) {" +
          "          return desc.value;" +
          "        }" +
          "        return desc.get === undefined ? undefined : _invoke(desc.get, value);" +
          "      }" +
          "      level = _getPrototypeOf(level);" +
          "    }" +
          "    return undefined;" +
          "  }" +
          "  function _fushiUnwrap(value) {" +
          "    try { return _numberValueOf(value); } catch (e) {}" +
          "    try { return _stringValueOf(value); } catch (e) {}" +
          "    try { return _booleanValueOf(value); } catch (e) {}" +
          "    if (_bigIntValueOf !== null) {" +
          "      try { return _bigIntValueOf(value); } catch (e) {}" +
          "    }" +
          "    return value;" +
          "  }" +
          "  function _fushiJson(value, key, stack) {" +
          "    if (value !== null && (typeof value === 'object' || typeof value === 'function')) {" +
          "      var toJSON = _fushiToJSON(value);" +
          "      if (typeof toJSON === 'function') {" +
          "        value = _invoke(toJSON, value, key);" +
          "      }" +
          "    }" +
          "    if (value !== null && typeof value === 'object' && !_isArray(value)) {" +
          "      var proto = _getPrototypeOf(value);" +
          "      if (proto !== _ObjectPrototype && proto !== null) {" +
          "        value = _fushiUnwrap(value);" +
          "      }" +
          "    }" +
          "    if (value === null) {" +
          "      return 'null';" +
          "    }" +
          "    var type = typeof value;" +
          "    if (type === 'boolean') {" +
          "      return value ? 'true' : 'false';" +
          "    }" +
          "    if (type === 'string' || type === 'number') {" +
          "      return _jsonStringify(value);" +
          "    }" +
          "    if (type === 'bigint') {" +
          "      throw new _TypeError('Do not know how to serialize a BigInt');" +
          "    }" +
          "    if (type !== 'object') {" +
          "      return undefined;" +
          "    }" +
          "    var depth = stack.depth;" +
          "    for (var i = 0; i < depth; i++) {" +
          "      if (stack[i] === value) {" +
          "        throw new _TypeError('Converting circular structure to JSON');" +
          "      }" +
          "    }" +
          "    stack[depth] = value;" +
          "    stack.depth = depth + 1;" +
          "    var out;" +
          "    if (_isArray(value)) {" +
          "      out = '[';" +
          "      var length = value.length;" +
          "      for (var j = 0; j < length; j++) {" +
          "        var item = _fushiJson(_hasOwn(value, j) ? value[j] : undefined, '' + j, stack);" +
          "        out += (j === 0 ? '' : ',') + (item === undefined ? 'null' : item);" +
          "      }" +
          "      out += ']';" +
          "    } else {" +
          "      out = '{';" +
          "      var keys = _keys(value);" +
          "      var first = true;" +
          "      for (var k = 0; k < keys.length; k++) {" +
          "        var name = keys[k];" +
          "        var member = _fushiJson(_hasOwn(value, name) ? value[name] : undefined, name, stack);" +
          "        if (member !== undefined) {" +
          "          out += (first ? '' : ',') + _jsonStringify(name) + ':' + member;" +
          "          first = false;" +
          "        }" +
          "      }" +
          "      out += '}';" +
          "    }" +
          "    stack.depth = depth;" +
          "    return out;" +
          "  }" +
          "  function _fushiArgsJson(args) {" +
          "    var stack = _create(null);" +
          "    stack.depth = 0;" +
          "    var out = '[';" +
          "    for (var i = 1; i < args.length; i++) {" +
          "      var item = _fushiJson(args[i], '' + (i - 1), stack);" +
          "      out += (i === 1 ? '' : ',') + (item === undefined ? 'null' : item);" +
          "    }" +
          "    return out + ']';" +
          "  }" +
          "  function _fushiResolved(value) {" +
          "    return new _Promise(function(resolve) { resolve(value); });" +
          "  }" +
          "  var _fushiAddEventListener = null;" +
          "  try { _fushiAddEventListener = _bind.call(window.addEventListener, window); } catch (e) { _fushiAddEventListener = null; }" +
          "  var _fushiBridgeToken = null;" +
          "  var _fushiIsTopFrame = false;" +
          "  try { _fushiIsTopFrame = (window.top == null || window.top === window); } catch (e) { _fushiIsTopFrame = false; }" +
          // Same-origin subframes (e.g. plugin content worlds) forward through the top frame's
          // invoker so their calls carry the token; that is no wider than calling
          // window.top.flutter_inappwebview.callHandler, which they can already do. Opaque-origin
          // (sandboxed) frames cannot read window.top and fall back to their own token-less path.
          // The top invoker is captured when this subframe's script runs, so later scripts (in
          // either frame) replacing it are not consulted; scripts of the top document that ran
          // before this subframe existed could already have replaced it (see PATCHES.md).
          "  var _fushiTopBridgeFn = function(name) {" +
          "    if (_fushiIsTopFrame) { return null; }" +
          "    try {" +
          "      var topBridge = window.top." + JAVASCRIPT_BRIDGE_NAME + ";" +
          "      if (topBridge != null && topBridge !== window." + JAVASCRIPT_BRIDGE_NAME + " && typeof topBridge[name] === 'function') { return topBridge[name]; }" +
          "    } catch (e) {}" +
          "    return null;" +
          "  };" +
          "  var _fushiTopInvoke = _fushiTopBridgeFn('_fushiInvoke');" +
          "  var _fushiTopHideContextMenu = _fushiTopBridgeFn('_fushiHideContextMenuCall');" +
          "  if (window." + JAVASCRIPT_BRIDGE_NAME + " != null && window." + JAVASCRIPT_BRIDGE_NAME + "._fushiBridgeInstalled !== true) {" +
          "    var _fushiBridge = window." + JAVASCRIPT_BRIDGE_NAME + ";" +
          "    _fushiBridge._fushiBridgeInstalled = true;" +
          "    var _fushiJavaMethod = function(name) {" +
          "      try {" +
          "        var method = _fushiBridge[name];" +
          "        if (typeof method === 'function') { return _bind.call(method, _fushiBridge); }" +
          "      } catch (e) {}" +
          "      return null;" +
          "    };" +
          "    var _fushiJavaCallHandler = _fushiJavaMethod('_callHandler');" +
          "    var _fushiJavaTokenCallHandler = _fushiJavaMethod('_fushiCallHandler');" +
          "    var _fushiJavaHideContextMenu = _fushiJavaMethod('_hideContextMenu');" +
          "    var _fushiJavaTokenHideContextMenu = _fushiJavaMethod('_fushiHideContextMenu');" +
          "    var _fushiJavaLockBridge = _fushiJavaMethod('_fushiLockBridge');" +
          "    var _fushiLocalInvoke = function(handlerName, callHandlerID, argsJson) {" +
          "      if (_fushiBridgeToken == null) {" +
          "        if (_fushiJavaCallHandler !== null) { _fushiJavaCallHandler(handlerName, callHandlerID, argsJson); return; }" +
          "        _fushiBridge._callHandler(handlerName, callHandlerID, argsJson);" +
          "      } else {" +
          "        if (_fushiJavaTokenCallHandler !== null) { _fushiJavaTokenCallHandler(handlerName, callHandlerID, argsJson, _fushiBridgeToken); return; }" +
          "        _fushiBridge._fushiCallHandler(handlerName, callHandlerID, argsJson, _fushiBridgeToken);" +
          "      }" +
          "    };" +
          "    var _fushiLocalHideContextMenu = function() {" +
          "      if (_fushiBridgeToken == null) {" +
          "        if (_fushiJavaHideContextMenu !== null) { _fushiJavaHideContextMenu(); return; }" +
          "        _fushiBridge._hideContextMenu();" +
          "      } else {" +
          "        if (_fushiJavaTokenHideContextMenu !== null) { _fushiJavaTokenHideContextMenu(_fushiBridgeToken); return; }" +
          "        _fushiBridge._fushiHideContextMenu(_fushiBridgeToken);" +
          "      }" +
          "    };" +
          "    var _fushiInvokeImpl = function(handlerName, callHandlerID, argsJson) {" +
          "      if (_fushiTopInvoke !== null) { _fushiTopInvoke(handlerName, callHandlerID, argsJson); } else { _fushiLocalInvoke(handlerName, callHandlerID, argsJson); }" +
          "    };" +
          "    var _fushiHideContextMenuImpl = function() {" +
          "      if (_fushiTopHideContextMenu !== null) { _fushiTopHideContextMenu(); } else { _fushiLocalHideContextMenu(); }" +
          "    };" +
          "    _fushiBridge._fushiInvoke = _fushiInvokeImpl;" +
          "    _fushiBridge._fushiHideContextMenuCall = _fushiHideContextMenuImpl;" +
          "    _fushiBridge.callHandler = function() {" +
          "      if (arguments[0] === '" + JavaScriptBridgeInterface.FUSHI_LOCK_BRIDGE_HANDLER_NAME + "') {" +
          "        return new _Promise(function(resolve, reject) {" +
          "          if (!_fushiIsTopFrame || _fushiBridgeToken != null) { resolve(false); return; }" +
          // Fushi patch (BUG-3762): the native side clears the lock in onPageStarted, which runs on
          // the UI thread and can land after this document's first scripts. Locking before the
          // platform-ready event (dispatched from onPageFinished, i.e. strictly later) could be
          // wiped by that late reset and leave the page believing it is locked while the bridge is
          // open again, so the lock request waits for platform-ready here.
          "          var doLock = function() {" +
          "            if (_fushiBridgeToken != null) { resolve(false); return; }" +
          "            var granted = null;" +
          "            try { granted = _fushiJavaLockBridge !== null ? _fushiJavaLockBridge() : _fushiBridge._fushiLockBridge(); } catch (e) { granted = null; }" +
          "            if (typeof granted === 'string' && granted.length >= 32) {" +
          "              _fushiBridgeToken = granted;" +
          "              resolve('" + FUSHI_BRIDGE_LOCKED_VALUE + "');" +
          "            } else {" +
          "              resolve(false);" +
          "            }" +
          "          };" +
          "          if (_fushiBridge._platformReady === true) { doLock(); return; }" +
          "          var onceOptions = _create(null);" +
          "          onceOptions.once = true;" +
          "          if (_fushiAddEventListener !== null) {" +
          "            _fushiAddEventListener('flutterInAppWebViewPlatformReady', function() { doLock(); }, onceOptions);" +
          "          } else {" +
          "            window.addEventListener('flutterInAppWebViewPlatformReady', function() { doLock(); }, onceOptions);" +
          "          }" +
          "        });" +
          "      }" +
          "      var _callHandlerID = _setTimeout(function(){});" +
          "      _fushiInvokeImpl(arguments[0], _callHandlerID, _fushiArgsJson(arguments));" +
          "      return new _Promise(function(resolve, reject) {" +
          "        window." + JAVASCRIPT_BRIDGE_NAME + "[_callHandlerID] = {resolve: resolve, reject: reject};" +
          "      });" +
          "    };" +
          "  }" +
          "  if (window.top != null && window.top !== window && window." + JAVASCRIPT_BRIDGE_NAME + " == null) {" +
          "    window." + JAVASCRIPT_BRIDGE_NAME + " = {};" +
          // No Java object in this frame: forward to the top frame's invoker (or, without one, its
          // Java _callHandler), both captured now. Only a frame where neither can be read at
          // injection (cross-origin top) keeps the upstream call-time lookup, which throws there.
          "    var _fushiTopCallHandler = null;" +
          "    if (_fushiTopInvoke === null) {" +
          "      try {" +
          "        var _fushiTopJava = window.top." + JAVASCRIPT_BRIDGE_NAME + ";" +
          "        if (_fushiTopJava != null && typeof _fushiTopJava._callHandler === 'function') { _fushiTopCallHandler = _bind.call(_fushiTopJava._callHandler, _fushiTopJava); }" +
          "      } catch (e) {}" +
          "    }" +
          "    window." + JAVASCRIPT_BRIDGE_NAME + ".callHandler = function() {" +
          "      if (arguments[0] === '" + JavaScriptBridgeInterface.FUSHI_LOCK_BRIDGE_HANDLER_NAME + "') {" +
          "        return _fushiResolved(false);" +
          "      }" +
          "      var _callHandlerID = _setTimeout(function(){});" +
          "      try {" +
          "        var argsJson = _fushiArgsJson(arguments);" +
          "        if (_fushiTopInvoke !== null) {" +
          "          _fushiTopInvoke(arguments[0], _callHandlerID, argsJson);" +
          "        } else if (_fushiTopCallHandler !== null) {" +
          "          _fushiTopCallHandler(arguments[0], _callHandlerID, argsJson);" +
          "        } else {" +
          "          var topBridge = window.top." + JAVASCRIPT_BRIDGE_NAME + ";" +
          "          if (typeof topBridge._fushiInvoke === 'function') {" +
          "            topBridge._fushiInvoke(arguments[0], _callHandlerID, argsJson);" +
          "          } else {" +
          "            topBridge._callHandler(arguments[0], _callHandlerID, argsJson);" +
          "          }" +
          "        }" +
          "        return new _Promise(function(resolve, reject) {" +
          "          window.top." + JAVASCRIPT_BRIDGE_NAME + "[_callHandlerID] = {resolve: resolve, reject: reject};" +
          "        });" +
          "      } catch (error) {" +
          "        return new _Promise(function(resolve, reject) { reject(error); });" +
          "      }" +
          "    };" +
          "  }" +
          "})();" +
          // Upstream utilities, outside the strict bridge closure (unchanged semantics).
          "(function() {" +
          "  if (window." + JAVASCRIPT_BRIDGE_NAME + " != null) {" +
          "    " + UTIL_JS_SOURCE +
          "  }" +
          "})();";

  public static final String PLATFORM_READY_JS_SOURCE = "(function() {" +
          "  if ((window.top == null || window.top === window) && window." + JAVASCRIPT_BRIDGE_NAME + " != null && window." + JAVASCRIPT_BRIDGE_NAME + "._platformReady == null) {" +
          "    window.dispatchEvent(new Event('flutterInAppWebViewPlatformReady'));" +
          "    window." + JAVASCRIPT_BRIDGE_NAME + "._platformReady = true;" +
          "  }" +
          "})();";
}

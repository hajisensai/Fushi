import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// Behaviour guard for the closure-safe `callHandler` of the five vendored /
/// overlaid flutter_inappwebview bridges (Windows, Android, iOS, macOS, Linux).
///
/// Invariant: once the plugin bridge script has run, no later page script can
/// observe or alter the handler name, the arguments or the bridge-lock token of
/// a call made through a `callHandler` reference the app captured at parse
/// time, whatever page-reachable primitive it hooks (JSON.stringify,
/// Array.prototype methods, Function.prototype.call/apply/bind,
/// Object.prototype / Array.prototype setters, getters and toJSON, Promise,
/// setTimeout, the platform postMessage / Java methods, `.caller`). The app
/// relies on it to call sensitive handlers registered under per-WebView secret
/// names while untrusted card / EPUB scripts run in the same realm.
///
/// A source scan cannot prove that (every hook is a different lookup), so this
/// test extracts the REAL JS from each platform source (resolving the C++ /
/// Java string concatenations and Swift interpolations with the known constant
/// values) and executes it in node (`vm` realms with a fake transport per
/// platform): the app captures callHandler, an attacker installs every hook,
/// the app calls a secret handler unlocked and after a bridge lock, and the
/// harness asserts the attacker saw nothing, the transport got exactly the
/// expected messages and the lock semantics (BUG-3762) are unchanged.
const String _bridgeName = 'flutter_inappwebview';
const String _lockName = '_fushiLockBridge';
const String _linuxBridgeSecret = 'linux-bridge-secret-5f0c1d9e7a2b4c6d';

/// Test cwd is always `fushi/`; the repository root is its parent.
final Directory _repoRoot = Directory.current.parent;

String _read(String relative) => File(
  '${_repoRoot.path}/$relative',
).readAsStringSync().replaceAll('\r\n', '\n');

/// Evaluates a C++ / Java constant string expression (`"a" + NAME + R"JS(b)JS"`)
/// starting at [start] and ending at the first top-level `;`. Identifiers (and
/// `name()` calls) are resolved through [resolve].
String _evalConcat(
  String source,
  int start,
  String Function(String identifier) resolve,
) {
  final StringBuffer out = StringBuffer();
  int i = start;
  bool expectOperand = true;
  while (i < source.length) {
    final String c = source[i];
    if (c == ' ' || c == '\n' || c == '\t') {
      i++;
      continue;
    }
    if (source.startsWith('//', i)) {
      i = source.indexOf('\n', i);
      continue;
    }
    if (source.startsWith('/*', i)) {
      i = source.indexOf('*/', i) + 2;
      continue;
    }
    if (c == ';') {
      expect(expectOperand, isFalse, reason: 'dangling + before ;');
      return out.toString();
    }
    if (c == '+') {
      expect(expectOperand, isFalse, reason: 'unexpected + at $i');
      expectOperand = true;
      i++;
      continue;
    }
    expect(expectOperand, isTrue, reason: 'missing + before offset $i');
    expectOperand = false;
    if (source.startsWith('R"', i)) {
      final int open = source.indexOf('(', i);
      final String delimiter = source.substring(i + 2, open);
      final String close = ')$delimiter"';
      // The raw string runs to the first `)delimiter"` (C++ raw strings have no
      // escapes), found by a forward scan of the token.
      int end = -1;
      for (int j = open + 1; j <= source.length - close.length; j++) {
        if (source.startsWith(close, j)) {
          end = j;
          break;
        }
      }
      expect(end, isNonNegative, reason: 'unterminated raw string at $i');
      out.write(source.substring(open + 1, end));
      i = end + close.length;
      continue;
    }
    if (c == '"') {
      i++;
      while (source[i] != '"') {
        if (source[i] == '\\') {
          final String next = source[i + 1];
          switch (next) {
            case '\n':
              break; // C++ line continuation.
            case 'n':
              out.write('\n');
            case 't':
              out.write('\t');
            case '"':
            case "'":
            case '\\':
              out.write(next);
            default:
              fail('unsupported escape \\$next at $i');
          }
          i += 2;
          continue;
        }
        out.write(source[i]);
        i++;
      }
      i++;
      continue;
    }
    final Match? ident = RegExp(
      r'[A-Za-z_][A-Za-z0-9_.]*(?:\(\))?',
    ).matchAsPrefix(source, i);
    expect(ident, isNotNull, reason: 'unexpected token at $i: $c');
    out.write(resolve(ident!.group(0)!));
    i = ident.end;
  }
  fail('unterminated expression');
}

/// `<declaration> = <expr>;` in [source]: the evaluated expression.
String _evalDeclaration(
  String source,
  String declaration,
  String Function(String identifier) resolve,
) {
  final int at = source.indexOf(declaration);
  expect(at, isNonNegative, reason: 'missing declaration: $declaration');
  return _evalConcat(source, at + declaration.length, resolve);
}

String _windowsBridgeJs() {
  final String header = _read(
    'packages/flutter_inappwebview_windows/windows/plugin_scripts_js/'
    'javascript_bridge_js.h',
  );
  String constant(String name) =>
      _evalDeclaration(header, 'const std::string $name =', constant);
  return constant('JAVASCRIPT_BRIDGE_JS_SOURCE');
}

String _linuxBridgeJs() {
  final String header = _read(
    'packages/flutter_inappwebview_linux/linux/plugin_scripts_js/'
    'javascript_bridge_js.h',
  );
  final String placeholder = _evalDeclaration(
    header,
    'inline static const std::string VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET =',
    (String id) => fail('unexpected identifier $id'),
  );
  final String js = _evalDeclaration(
    header,
    'static std::string JAVASCRIPT_BRIDGE_JS_SOURCE() {\n    return',
    (String id) => switch (id) {
      'get_JAVASCRIPT_BRIDGE_NAME()' => _bridgeName,
      'VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET' => placeholder,
      'WINDOW_ID_VARIABLE_JS_SOURCE()' => 'window._${_bridgeName}_windowId',
      _ => fail('unexpected identifier $id'),
    },
  );
  // JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT replaces the first placeholder.
  expect(js, contains(placeholder));
  return js.replaceFirst(placeholder, _linuxBridgeSecret);
}

String _appleBridgeJs(String platform) {
  final String swift = _read(
    'ci/patches/hosted/flutter_inappwebview_$platform-1.1.2/$platform/'
    'Classes/PluginScriptsJS/JavaScriptBridgeJS.swift',
  );
  expect(swift, contains('let JAVASCRIPT_BRIDGE_NAME = "$_bridgeName"'));
  const String open = 'let JAVASCRIPT_BRIDGE_JS_SOURCE = """\n';
  // The multi-line literal runs from its opening line to the first closing
  // delimiter line (the bridge source itself contains no `"""`).
  final List<String> afterOpen = swift.split(open);
  expect(afterOpen, hasLength(2), reason: 'exactly one $open');
  final String literal = afterOpen[1].split('\n"""').first;
  // `\(NAME)` -> NAME without a capture group: the whole match minus `\(` and `)`.
  final String js = literal.replaceAllMapped(RegExp(r'\\\(\w+\)'), (Match m) {
    final String interpolation = m.group(0)!;
    return switch (interpolation.substring(2, interpolation.length - 1)) {
      'JAVASCRIPT_BRIDGE_NAME' => _bridgeName,
      // Upstream WebMessageChannelJS.swift / WindowIdJS.swift constants.
      'WEB_MESSAGE_CHANNELS_VARIABLE_NAME' =>
        'window.$_bridgeName._webMessageChannels',
      'WINDOW_ID_VARIABLE_JS_SOURCE' => 'window._${_bridgeName}_windowId',
      // Separate upstream scripts appended to the source; not part of the
      // callHandler bridge.
      'WEB_MESSAGE_LISTENER_JS_SOURCE' || 'UTIL_JS_SOURCE' => '',
      _ => fail('unexpected Swift interpolation ${m.group(0)}'),
    };
  });
  expect(
    js,
    isNot(contains(r'\')),
    reason: 'the bridge literal must not rely on Swift escapes',
  );
  return js;
}

const String _androidRoot =
    'third_party/flutter_inappwebview_android/android/src/main/java/com/'
    'pichillilorenzo/flutter_inappwebview_android';

({String bridge, String platformReady}) _androidBridgeJs() {
  final String java = _read(
    '$_androidRoot/plugin_scripts_js/JavaScriptBridgeJS.java',
  );
  final String bridgeInterface = _read(
    '$_androidRoot/webview/JavaScriptBridgeInterface.java',
  );
  String constant(String name) {
    if (name.startsWith('JavaScriptBridgeInterface.')) {
      return _evalDeclaration(
        bridgeInterface,
        'public static final String '
        '${name.substring('JavaScriptBridgeInterface.'.length)} =',
        (String id) => fail('unexpected identifier $id'),
      );
    }
    return _evalDeclaration(
      java,
      'public static final String $name =',
      constant,
    );
  }

  return (
    bridge: constant('JAVASCRIPT_BRIDGE_JS_SOURCE'),
    platformReady: constant('PLATFORM_READY_JS_SOURCE'),
  );
}

void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe();

  test('the source evaluator extracts every platform bridge script', () {
    // Pins the extraction itself, so a source restructure that the evaluator
    // misreads fails loudly instead of feeding node a truncated script.
    expect(_windowsBridgeJs(), contains('bridge.callHandler = function()'));
    expect(_linuxBridgeJs(), contains("var bridgeSecret = '"));
    expect(_appleBridgeJs('ios'), equals(_appleBridgeJs('macos')));
    expect(_androidBridgeJs().bridge, contains("'use strict';"));
  });

  test(
    'captured callHandler leaks nothing to page hooks and keeps the lock '
    'semantics (executes the real bridge JS of all five platforms in node)',
    () async {
      final String node = runtime.requireNode();
      final ({String bridge, String platformReady}) android =
          _androidBridgeJs();
      final NodeHarnessResult result = await runNodeHarness(
        node,
        'test/build/inappwebview_bridge_closure_safe_test.mjs',
        <String, Object>{
          'windows': _windowsBridgeJs(),
          'linux': _linuxBridgeJs(),
          'linuxBridgeSecret': _linuxBridgeSecret,
          'ios': _appleBridgeJs('ios'),
          'macos': _appleBridgeJs('macos'),
          'android': android.bridge,
          'androidPlatformReady': android.platformReady,
          'lockName': _lockName,
        },
        timeout: const Duration(seconds: 60),
      );
      expect(
        result.exitCode,
        0,
        reason:
            'closure-safe bridge harness failed.\n'
            'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      for (final String platform in <String>[
        'windows',
        'linux',
        'ios',
        'macos',
        'android',
      ]) {
        expect(
          result.stdout,
          contains('[$platform] ok'),
          reason: 'every platform scenario must run to completion',
        );
      }
      expect(result.stdout, contains('all assertions passed'));
    },
    skip: runtime.skipReason,
  );
}

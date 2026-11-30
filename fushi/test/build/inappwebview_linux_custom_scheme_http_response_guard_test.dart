import 'dart:io';

import 'package:test/test.dart';

/// Source guard for the Linux custom-scheme HTTP response patch (BUG-5628).
///
/// Card media on Linux is served over `fushi-srs://` through the vendored
/// `packages/flutter_inappwebview_linux`. Platform interface 1.3.0's
/// `CustomSchemeResponse` has no status / headers, so the app sends them as
/// extra map keys (`LinuxCustomSchemeResponse`) and native finishes the request
/// with `webkit_uri_scheme_request_finish_with_response`. None of this C++ is on
/// any Dart test's compile surface (and the Windows / Android CI hosts never
/// build it), so the guard pins the pieces whose loss silently puts `<audio>` /
/// `<video>` on Linux back to "200, whole file, not seekable":
/// the request headers (`Range`) handed to Dart, the three optional response
/// keys parsed natively, the finish-with-response path with status and
/// `SoupMessageHeaders`, and the Dart subclass that emits the keys.

/// Test cwd is always `fushi/`; the repository root is its parent.
final Directory _repoRoot = Directory.current.parent;

const String _root = 'packages/flutter_inappwebview_linux';

String _read(String relative) => File(
  '${_repoRoot.path}/$relative',
).readAsStringSync().replaceAll('\r\n', '\n');

/// Returns the brace-balanced body of the function whose signature starts with
/// [signature].
String _functionBody(String source, String signature) {
  final int start = source.indexOf(signature);
  expect(start, isNonNegative, reason: 'missing function: $signature');
  final int open = source.indexOf('{', start);
  int depth = 0;
  for (int i = open; i < source.length; i++) {
    final String c = source[i];
    if (c == '{') depth++;
    if (c == '}') {
      depth--;
      if (depth == 0) return source.substring(open, i + 1);
    }
  }
  fail('unbalanced braces in $signature');
}

void main() {
  late String cc;

  setUpAll(() => cc = _read('$_root/linux/in_app_webview/in_app_webview.cc'));

  test('request headers (Range) are forwarded to Dart', () {
    final String handler = _functionBody(
      cc,
      'void InAppWebView::OnCustomSchemeRequest(',
    );
    expect(handler, contains('webkit_uri_scheme_request_get_http_headers('));
    expect(handler, contains('soup_message_headers_iter_next('));
    expect(
      handler,
      contains('std::make_shared<WebResourceRequest>(url_str, method_str, '),
    );
    expect(handler, contains('headers_map'));
  });

  test('native response type parses the optional HTTP fields', () {
    final String h = _read('$_root/linux/types/custom_scheme_response.h');
    expect(h, contains('std::optional<int64_t> statusCode;'));
    expect(h, contains('std::optional<std::string> reasonPhrase;'));
    expect(
      h,
      contains('std::optional<std::map<std::string, std::string>> headers;'),
    );
    expect(h, contains('bool hasHttpResponseFields() const'));

    final String impl = _read('$_root/linux/types/custom_scheme_response.cc');
    expect(
      impl,
      contains('get_optional_fl_map_value<int64_t>(map, "statusCode")'),
    );
    expect(
      impl,
      contains('get_optional_fl_map_value<std::string>(map, "reasonPhrase")'),
    );
    expect(
      impl,
      contains(
        'get_optional_fl_map_value<std::map<std::string, std::string>>'
        '(map, "headers")',
      ),
    );
  });

  test('explicit status / headers finish with a WebKitURISchemeResponse', () {
    final String finish = _functionBody(
      cc,
      'static void FinishCustomSchemeRequest(',
    );
    for (final String call in <String>[
      'webkit_uri_scheme_response_new(',
      'webkit_uri_scheme_response_set_status(schemeResponse, status, reason)',
      'webkit_uri_scheme_response_set_content_type(',
      'soup_message_headers_new(SOUP_MESSAGE_HEADERS_RESPONSE)',
      'soup_message_headers_append(',
      'webkit_uri_scheme_response_set_http_headers(',
      'webkit_uri_scheme_request_finish_with_response(',
    ]) {
      expect(finish, contains(call), reason: 'missing $call');
    }
    // The app's status code is used when it is a valid HTTP code; 200 otherwise.
    expect(finish, contains('guint status = 200;'));
    expect(finish, contains('response.statusCode.value() <= 599'));
    // App headers are appended as given; Content-Type is added only when the
    // app didn't set one.
    expect(finish, contains('if (!hasContentType && !mediaType.empty()) {'));
    // No synthesised CORS header: the card shell is served from the scheme
    // itself (fushi-srs://srs.local/), so its loads are same-origin.
    expect(finish, isNot(contains('Access-Control-Allow-Origin')));
    // An empty body is a valid reply here (416 / 404).
    expect(finish, contains('g_memory_input_stream_new()'));
    // set_http_headers takes ownership: the headers must not be freed after.
    expect(finish, isNot(contains('soup_message_headers_free(')));
    expect(finish, isNot(contains('soup_message_headers_unref(')));

    final String handler = _functionBody(
      cc,
      'void InAppWebView::OnCustomSchemeRequest(',
    );
    // An empty body is only an error when the app sent no HTTP fields.
    expect(
      handler,
      contains('response->data.empty() && !response->hasHttpResponseFields()'),
    );
    expect(handler, contains('FinishCustomSchemeRequest(request, *response);'));
    // Every reply goes through the helper: the header-less finish cannot carry
    // a status code or Content-Range.
    expect(
      RegExp(r'webkit_uri_scheme_request_finish\(').hasMatch(handler),
      isFalse,
    );
  });

  test('custom schemes are not registered as CORS-enabled', () {
    final String register = _functionBody(
      cc,
      'void InAppWebView::RegisterCustomSchemes(',
    );
    expect(register, contains('webkit_web_context_register_uri_scheme('));
    expect(
      register,
      isNot(
        contains('webkit_security_manager_register_uri_scheme_as_cors_enabled'),
      ),
    );
  });

  test('Dart subclass emits the keys native reads, only when set', () {
    final String dart = _read(
      '$_root/lib/src/types/linux_custom_scheme_response.dart',
    );
    expect(
      dart,
      contains(
        'class LinuxCustomSchemeResponse extends CustomSchemeResponse {',
      ),
    );
    expect(dart, contains("'statusCode': ?statusCode,"));
    expect(dart, contains("'reasonPhrase': ?reasonPhrase,"));
    expect(dart, contains("'headers': ?headers,"));
    expect(
      _read('$_root/lib/src/main.dart'),
      contains("export 'types/linux_custom_scheme_response.dart';"),
    );
    // The Linux controller forwards whatever toMap() returns, unchanged.
    final String controller = _read(
      '$_root/lib/src/in_app_webview/in_app_webview_controller.dart',
    );
    final int start = controller.indexOf(
      'case "onLoadResourceWithCustomScheme":',
    );
    final int end = controller.indexOf('case "onCallJsHandler":', start);
    expect(start, isNonNegative);
    expect(end, greaterThan(start));
    expect(controller.substring(start, end), contains('?.toMap()'));
  });
}

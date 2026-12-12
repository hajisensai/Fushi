import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';

/// WebView2's `COREWEBVIEW2_WEB_RESOURCE_CONTEXT` of a `WebResourceRequested`
/// request (Fushi, BUG-6139). The wire names are written by
/// `webResourceContextName` in `windows/types/web_resource_request.cpp`.
///
/// [document] covers the main frame's document **and** every iframe document;
/// [WebResourceRequest.isForMainFrame] tells them apart.
enum WindowsWebResourceContext {
  document('document'),
  stylesheet('stylesheet'),
  image('image'),
  media('media'),
  font('font'),
  script('script'),
  xmlHttpRequest('xmlHttpRequest'),
  fetch('fetch'),
  textTrack('textTrack'),
  eventSource('eventSource'),
  websocket('websocket'),
  manifest('manifest'),
  signedExchange('signedExchange'),
  ping('ping'),
  cspViolationReport('cspViolationReport'),
  other('other');

  const WindowsWebResourceContext(this.wireName);

  /// Name on the method channel.
  final String wireName;

  /// The context named [wireName]; null for a missing or unknown name.
  static WindowsWebResourceContext? fromWireName(Object? wireName) {
    if (wireName is! String) return null;
    for (final WindowsWebResourceContext value in values) {
      if (value.wireName == wireName) return value;
    }
    return null;
  }
}

/// The [WebResourceRequest] the Windows implementation hands to
/// `shouldInterceptRequest` / `onLoadResourceWithCustomScheme` (Fushi, BUG-6139).
///
/// The platform interface has no resource type, but WebView2 knows it: callers
/// that care (the adblock wiring) read [resourceContext] after an `is` check;
/// everyone else sees a plain [WebResourceRequest].
///
/// What the fields mean on Windows:
/// * [isForMainFrame]: true only for the main frame's document request
///   (Android semantics). Sub-resources and iframe documents are false.
/// * [isRedirect] / [hasGesture]: only known for the main frame's document
///   (taken from the main-frame navigation it answers); null otherwise, because
///   WebView2 does not report them per request.
class WindowsWebResourceRequest extends WebResourceRequest {
  WindowsWebResourceRequest({
    required super.url,
    super.headers,
    super.method,
    super.hasGesture,
    super.isForMainFrame,
    super.isRedirect,
    this.resourceContext,
  });

  /// WebView2's resource context; null when the native side did not send one.
  final WindowsWebResourceContext? resourceContext;

  /// Decodes the native request map (`WebResourceRequest::toEncodableMap`).
  static WindowsWebResourceRequest? fromMap(Map<String, dynamic>? map) {
    final WebResourceRequest? base = WebResourceRequest.fromMap(map);
    if (map == null || base == null) return null;
    return WindowsWebResourceRequest(
      url: base.url,
      headers: base.headers,
      method: base.method,
      hasGesture: base.hasGesture,
      isForMainFrame: base.isForMainFrame,
      isRedirect: base.isRedirect,
      resourceContext: WindowsWebResourceContext.fromWireName(
        map['resourceContext'],
      ),
    );
  }

  @override
  Map<String, dynamic> toMap() => <String, dynamic>{
    ...super.toMap(),
    'resourceContext': resourceContext?.wireName,
  };

  @override
  String toString() =>
      'WindowsWebResourceRequest{${super.toString()}, resourceContext: $resourceContext}';
}

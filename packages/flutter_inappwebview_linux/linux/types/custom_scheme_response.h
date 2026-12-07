#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_CUSTOM_SCHEME_RESPONSE_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_CUSTOM_SCHEME_RESPONSE_H_

#include <flutter_linux/flutter_linux.h>

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace flutter_inappwebview_plugin {

/**
 * CustomSchemeResponse - Response for custom URI scheme requests.
 *
 * This class represents the response returned by the onLoadResourceWithCustomScheme
 * event. It allows loading a specific resource with custom scheme.
 */
class CustomSchemeResponse {
 public:
  // Data to be returned for the custom scheme request
  std::vector<uint8_t> data;

  // Content-Type of the data, such as "image/png"
  std::string contentType;

  // Content-Encoding of the data, such as "utf-8"
  std::string contentEncoding;

  // Fushi patch (BUG-5628): optional HTTP status / reason phrase / response
  // headers. Platform interface 1.3.0 has no such fields; the app sends them as
  // extra keys of the response map (Dart `LinuxCustomSchemeResponse`).
  // FinishCustomSchemeRequest (in_app_webview.cc) answers with them through
  // webkit_uri_scheme_request_finish_with_response, so media can be answered
  // with 206 / 416 and Accept-Ranges / Content-Range.
  std::optional<int64_t> statusCode;
  std::optional<std::string> reasonPhrase;
  std::optional<std::map<std::string, std::string>> headers;

  // True when the app asked for an explicit HTTP status or headers.
  bool hasHttpResponseFields() const {
    return statusCode.has_value() || headers.has_value();
  }

  CustomSchemeResponse();
  explicit CustomSchemeResponse(FlValue* map);
  ~CustomSchemeResponse() = default;

  FlValue* toFlValue() const;
};

}  // namespace flutter_inappwebview_plugin

#endif  // FLUTTER_INAPPWEBVIEW_PLUGIN_CUSTOM_SCHEME_RESPONSE_H_

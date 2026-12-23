// 应用外查词浮窗（Windows WebView2 / Linux WebKitGTK / macOS WKWebView）的资源
// Content-Type 唯一出口（拍板 review-overlay-mime-single-source）。
//
// 浮窗页面里的资源只有两类来源，类型都只在 Dart 这里定：
//  - 词典媒体与大结果词条（`image://` / `dictmedia://` / 词条取回地址）：经反向
//    `getMedia` 回包，字节与 Content-Type 一起下发（[OverlayResourceReply]）。
//    词典媒体的类型与 app 内 WebView 同口径，取自 `DictionaryMediaRequest.contentType`。
//  - 弹窗自带的静态资源（flutter_assets/assets/popup）：Linux / macOS 用自定义
//    scheme 伺服，`prepare` 时随目录一起下发「相对路径 → Content-Type」清单
//    （[popupAssetContentTypes]）。Windows 用 WebView2 的虚拟主机映射，不需要清单。
//
// 原生侧只照单使用，不再按 URL 扩展名自猜类型；守卫
// `test/native/overlay_native_mime_single_source_guard_test.dart` 禁止三端浮窗源码
// 里再出现扩展名到 MIME 的映射。
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show mimeTypeForFilePath;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:path/path.dart' as p;

/// `getMedia` 回包里字节的键（原生三端按同名键读）。
const String kOverlayReplyDataKey = 'data';

/// `getMedia` 回包里 Content-Type 的键（原生三端按同名键读）。
const String kOverlayReplyContentTypeKey = 'contentType';

/// `prepare` 参数里弹窗静态资源类型清单的键（Linux / macOS 按同名键读）。
const String kOverlayAssetContentTypesKey = 'assetContentTypes';

/// 浮窗下发给原生的 Content-Type：文本类补 `charset=utf-8`。
///
/// 与 app 内 WebView 同口径（`dictionary_webview_media.dart` 对 `text/*` 声明
/// utf-8 编码）；InAppWebView 的编码是单独参数，原生浮窗只有一个 Content-Type
/// 头，所以编码并进这一个值里。已带参数（含 `;`）的原样返回。
String overlayWireContentType(String mime) {
  if (mime.contains(';')) return mime;
  final bool textual =
      mime.startsWith('text/') ||
      mime == 'application/javascript' ||
      mime == 'application/json';
  return textual ? '$mime; charset=utf-8' : mime;
}

/// 浮窗一份资源的回包：字节 + 下发的 Content-Type。没有这份资源时回 null（原生回 404）。
class OverlayResourceReply {
  /// [mime] 是资源本身的 MIME（不带参数），下发值经 [overlayWireContentType] 得出。
  OverlayResourceReply({required this.data, required String mime})
    : contentType = overlayWireContentType(mime);

  final Uint8List data;

  /// 原生直接写进 Content-Type 头的值。
  final String contentType;

  /// 方法通道上的形状：`{data: Uint8List, contentType: String}`。
  Map<String, Object> toWire() => <String, Object>{
    kOverlayReplyDataKey: data,
    kOverlayReplyContentTypeKey: contentType,
  };
}

/// 弹窗静态资源目录 [assetsDir] 下每个文件的「相对路径（`/` 分隔）→ Content-Type」。
///
/// 类型查 fushi_core 的单一 MIME 表（[mimeTypeForFilePath]）。目录不存在时回空表
/// （原生照旧对每个请求回 404）。
Future<Map<String, String>> popupAssetContentTypes(String assetsDir) async {
  final Directory dir = Directory(assetsDir);
  if (!await dir.exists()) return <String, String>{};
  final Map<String, String> types = <String, String>{};
  await for (final FileSystemEntity entity in listTree(
    dir.path,
    followLinks: true,
  )) {
    if (entity is! File) continue;
    final String relative = p
        .relative(entity.path, from: assetsDir)
        .replaceAll(r'\', '/');
    types[relative] = overlayWireContentType(mimeTypeForFilePath(relative));
  }
  return types;
}

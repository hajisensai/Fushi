import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// WebView 拦截响应（`shouldInterceptRequest`）的唯一构造口（BUG-5671）。
///
/// Android 上拦截回调的应答是一条平台通道回包：`StandardMessageCodec` 在**主线程**把整块
/// `data` 解码成 Java `byte[]`，堆上限 256 MB（无 largeHeap）。漫画页图、EPUB 插图、整章
/// HTML、词典字体动辄 1–14 MB，翻页高峰几张一起回来就在 `readBytes` 里 OOM 闪退
/// （反馈簇 np_2kWQxw0，19 份）。所以大响应体不走通道：Dart 把字节写成临时目录里的一次性
/// 文件，回包只带路径（`fushiBodyFile` 键）；vendored `flutter_inappwebview_android` 的
/// `FushiResponseBody` 在 WebView 的 IO 线程上打开文件交给 WebView 流式读，打开后即删。
/// 磁盘上本来就有的原样文件（插图、原图页）连写都不用写，直接交路径（[webViewFileResponse]）。
///
/// 其余平台没有这个限制（Apple 的 `CustomSchemeResponse` / Windows fork / Linux 不经 Java 堆），
/// 照旧把字节放进 `data`。
///
/// `lib/` 里不得直接 `WebResourceResponse(`：都经这里（守卫
/// `test/webview/webview_resource_response_test.dart`）。
///
/// 超过这个字节数的响应体在 Android 上落盘交接；小于它的照旧走通道（错误页、JSON、小图标）。
const int kWebViewBodySpillThreshold = 128 * 1024;

/// 一次性响应体文件的兜底删除延时：原生侧打开后立即删除；没打开（WebView 在等回包时
/// 被销毁、回包被丢弃）的由这里收尾。也是启动清扫的判据：比它旧的文件一定已过期
/// （见 [_prepareSpillDirectory]）。
const Duration kWebViewBodySpillTtl = Duration(minutes: 2);

/// 测试用：强制开 / 关落盘交接（缺省只在 Android 开）。
@visibleForTesting
bool? debugWebViewBodySpillOverride;

/// 测试用：替换一次性响应体文件的目录（缺省 `<临时根>/fushi_webview_body`）。
@visibleForTesting
Future<Directory> Function()? debugWebViewBodySpillDirectory;

/// 测试用：清掉本进程的目录准备结果（换了 [debugWebViewBodySpillDirectory] 之后调）。
@visibleForTesting
void debugResetWebViewBodySpill() {
  _spillDirectory = null;
  _spillLeftoversCleared = false;
}

bool get _spillEnabled =>
    debugWebViewBodySpillOverride ?? (!kIsWeb && Platform.isAndroid);

/// 响应体是磁盘文件的拦截响应：通道回包里 `data` 为空，只带路径。
///
/// 只有 vendored Android 插件认得 `fushiBodyFile`；所以只在 Android 上构造（[webViewResponse]
/// / [webViewFileResponse] 负责判定）。要拿字节（例如转成 Apple 的 `CustomSchemeResponse`）
/// 用 [webViewResponseBody]。
final class WebViewFileBodyResponse extends WebResourceResponse {
  WebViewFileBodyResponse({
    required this.bodyFile,
    required this.deleteAfterOpen,
    super.contentEncoding,
    super.contentType,
    super.headers,
    super.reasonPhrase,
    super.statusCode,
  }) : super(data: null);

  /// 响应体文件的绝对路径。
  final String bodyFile;

  /// 原生侧打开后是否删除（只有一次性文件才删；原生侧另外校验它在一次性目录里）。
  final bool deleteAfterOpen;

  @override
  Map<String, dynamic> toMap() => <String, dynamic>{
    ...super.toMap(),
    'fushiBodyFile': bodyFile,
    'fushiBodyFileDelete': deleteAfterOpen,
  };

  @override
  String toString() =>
      'WebViewFileBodyResponse{bodyFile: $bodyFile, deleteAfterOpen: '
      '$deleteAfterOpen, contentType: $contentType, statusCode: $statusCode}';
}

/// 带字节响应体的拦截响应。参数与 [WebResourceResponse] 的构造函数一一对应（缺省值相同）。
/// Android 上 [data] 达到 [kWebViewBodySpillThreshold] 就落盘交接；落盘失败（磁盘满等）
/// 记日志后退回旧行为（字节走通道）——页面能显示比少一次闪退风险更要紧，且失败是罕见路径。
Future<WebResourceResponse> webViewResponse({
  required Uint8List data,
  String? contentEncoding = 'utf-8',
  String? contentType = '',
  Map<String, String>? headers,
  String? reasonPhrase,
  int? statusCode,
}) async {
  if (_spillEnabled && data.length >= kWebViewBodySpillThreshold) {
    final String? path = await _spill(data);
    if (path != null) {
      return WebViewFileBodyResponse(
        bodyFile: path,
        deleteAfterOpen: true,
        contentEncoding: contentEncoding,
        contentType: contentType,
        headers: headers,
        reasonPhrase: reasonPhrase,
        statusCode: statusCode,
      );
    }
  }
  return WebResourceResponse(
    contentEncoding: contentEncoding,
    contentType: contentType,
    headers: headers,
    reasonPhrase: reasonPhrase,
    statusCode: statusCode,
    data: data,
  );
}

/// 响应体为空的拦截响应（错误页、拒绝）。同步：没有字节要交接。
WebResourceResponse webViewEmptyResponse({
  String? contentEncoding = 'utf-8',
  String? contentType = '',
  Map<String, String>? headers,
  String? reasonPhrase,
  int? statusCode,
}) => WebResourceResponse(
  contentEncoding: contentEncoding,
  contentType: contentType,
  headers: headers,
  reasonPhrase: reasonPhrase,
  statusCode: statusCode,
  data: Uint8List(0),
);

/// 响应体就是磁盘上 [file] 的原样内容。Android 上直接交路径（不读、不拷、原生侧不删）；
/// 其余平台读出字节。读不到抛 [FileSystemException]（与原先 `readAsBytes` 一致）；
/// Android 上原生侧打不开时答 404。
Future<WebResourceResponse> webViewFileResponse(
  File file, {
  String? contentEncoding = 'utf-8',
  String? contentType = '',
  Map<String, String>? headers,
  String? reasonPhrase,
  int? statusCode,
}) async {
  if (_spillEnabled) {
    return WebViewFileBodyResponse(
      bodyFile: file.absolute.path,
      deleteAfterOpen: false,
      contentEncoding: contentEncoding,
      contentType: contentType,
      headers: headers,
      reasonPhrase: reasonPhrase,
      statusCode: statusCode,
    );
  }
  return webViewResponse(
    data: await file.readAsBytes(),
    contentEncoding: contentEncoding,
    contentType: contentType,
    headers: headers,
    reasonPhrase: reasonPhrase,
    statusCode: statusCode,
  );
}

/// [response] 的响应体字节（文件交接的读回文件）。给要把拦截响应转成别的传输
/// （`CustomSchemeResponse`、回环服务）的调用方用；文件没了返回空。
Future<Uint8List> webViewResponseBody(WebResourceResponse response) async {
  if (response is WebViewFileBodyResponse) {
    try {
      return await File(response.bodyFile).readAsBytes();
    } on FileSystemException {
      return Uint8List(0);
    }
  }
  return response.data ?? Uint8List(0);
}

Future<Directory>? _spillDirectory;

/// 本进程是否已清扫过残留（只扫一次：之后重建目录只建不扫）。
bool _spillLeftoversCleared = false;

/// 本进程的一次性响应体目录：第一次用时清掉过期残留再建。
///
/// 只删比 [kWebViewBodySpillTtl] 旧的文件，不整目录删：Android 上 `:popup`（词典弹窗）、
/// `:second_screen`（副屏）是独立进程，与主进程共用同一个 cacheDir 和这个目录。哪个进程
/// 先来都整目录删的话，会删掉别的进程刚写好、原生侧还没打开的文件，那一张图 / 一章就
/// 404。比 TTL 旧的文件，写它的进程自己的兜底删除也早该删了，删掉不会误伤在途文件。
Future<Directory> _prepareSpillDirectory() async {
  final Directory dir =
      await (debugWebViewBodySpillDirectory?.call() ??
          AppPaths.tempRootDirectory().then(
            (Directory root) => Directory(
              AppStorageArea.webViewResponseBodyTemp.pathUnder(root.path),
            ),
          ));
  if (!_spillLeftoversCleared && dir.existsSync()) {
    await _sweepExpiredSpillFiles(dir);
  }
  _spillLeftoversCleared = true;
  await dir.create(recursive: true);
  return dir;
}

/// 删掉 [dir] 里修改时间早于 [kWebViewBodySpillTtl] 之前的一次性文件。
Future<void> _sweepExpiredSpillFiles(Directory dir) async {
  final DateTime expiredBefore = DateTime.now().subtract(kWebViewBodySpillTtl);
  try {
    await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        if ((await entity.stat()).modified.isBefore(expiredBefore)) {
          await entity.delete();
        }
      } on FileSystemException {
        // 别的进程刚好打开后删掉了它，或清不掉：文件名随机，不会撞，下次启动再扫。
      }
    }
  } on FileSystemException {
    // 目录被「清除缓存」并发删掉：下面重建。
  }
}

final Random _random = Random.secure();

String _randomName() {
  final StringBuffer name = StringBuffer();
  for (int i = 0; i < 16; i++) {
    name.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return name.toString();
}

/// 把 [data] 写成一次性文件，返回路径；失败返回 null。
///
/// 目录是可清的缓存区域（存储页「清除缓存」会整个删掉）：写失败时重建目录再试一次。
Future<String?> _spill(Uint8List data) async {
  try {
    try {
      return await _spillInto(await _spillDir(), data);
    } on FileSystemException {
      _spillDirectory = null;
      return await _spillInto(await _spillDir(), data);
    }
  } on Object catch (error, stackTrace) {
    ErrorLogService.instance.log(
      'WebView.spillResponseBody',
      error,
      stackTrace,
    );
    return null;
  }
}

Future<Directory> _spillDir() async {
  final Future<Directory> pending = _spillDirectory ??=
      _prepareSpillDirectory();
  try {
    return await pending;
  } on Object {
    if (identical(_spillDirectory, pending)) _spillDirectory = null;
    rethrow;
  }
}

Future<String> _spillInto(Directory dir, Uint8List data) async {
  final File file = File(
    '${dir.path}${Platform.pathSeparator}${_randomName()}.body',
  );
  await file.writeAsBytes(data, flush: false);
  Timer(kWebViewBodySpillTtl, () {
    file.delete().then<void>((_) {}, onError: (Object _) {});
  });
  return file.path;
}

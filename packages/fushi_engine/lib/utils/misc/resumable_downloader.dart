import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/sync/repr_digest.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';
import 'package:meta/meta.dart';

typedef ResumableDownloadOpen =
    Future<ResumableDownloadResponse> Function(
      Uri uri,
      Map<String, String> headers,
    );

typedef ResumableDownloadProgress = void Function(int received, int? total);

typedef ResumableDownloadMeta = void Function(ResumableDownloadMetaInfo info);

class ResumableDownloadResponse {
  const ResumableDownloadResponse({
    required this.statusCode,
    required this.headers,
    required this.stream,
  });

  factory ResumableDownloadResponse.bytes({
    required int statusCode,
    required List<int> body,
    Map<String, String> headers = const <String, String>{},
  }) {
    return ResumableDownloadResponse(
      statusCode: statusCode,
      headers: headers,
      stream: Stream<List<int>>.value(body),
    );
  }

  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>> stream;

  String? header(String name) {
    final String lower = name.toLowerCase();
    for (final MapEntry<String, String> entry in headers.entries) {
      if (entry.key.toLowerCase() == lower) return entry.value;
    }
    return null;
  }
}

@immutable
class ResumableDownloadState {
  const ResumableDownloadState({this.etag, this.lastModified});

  final String? etag;
  final String? lastModified;

  String? get ifRange {
    final String? e = etag;
    if (e != null && e.isNotEmpty) return e;
    final String? lm = lastModified;
    if (lm != null && lm.isNotEmpty) return lm;
    return null;
  }
}

/// 一次下载相对已有 `.part` 断点的**实际处置**，三态互斥。
///
/// 之前用 `resumed` / `restartedFromZero` 两个 bool 编码，`false/false` 同时表示
/// 「本来就没断点可续」和「结论还没出来」，消费端无法把「没这回事」与「续传失败」
/// 分开，UI 于是把全新下载渲染成「未续传」。收成一个枚举后 [none] 就是明确的
/// 「本次没有可报的续传事实」，UI 据此整行不渲染。
enum DownloadResumeOutcome {
  /// 没有可续的 `.part`（或首响应尚未到达、结论未定）：本次不涉及续传。
  none,

  /// 服务器接受了 Range（206 且起点匹配）：真正从断点续上。
  resumed,

  /// 请求了 Range 但服务器忽略（200 / 416）：旧 part 已丢弃，从 0 全量重写。
  restartedFromZero,
}

@immutable
class ResumableDownloadMetaInfo {
  const ResumableDownloadMetaInfo({
    required this.etag,
    required this.lastModified,
    required this.totalBytes,
    required this.resumeOutcome,
    required this.writeOffset,
  });

  final String? etag;
  final String? lastModified;
  final int? totalBytes;

  /// 本次相对已有断点的实际处置。
  final DownloadResumeOutcome resumeOutcome;

  /// body 实际写入的起始偏移（续传 = resumeOffset；全量重写 = 0）。
  final int writeOffset;
}

class ResumableDownloadIntegrityException implements Exception {
  const ResumableDownloadIntegrityException(this.message);
  final String message;
  @override
  String toString() => 'ResumableDownloadIntegrityException: $message';
}

/// 等一次 [ResumableDownloadOpen] 的响应头，[firstByteTimeout] 内没到就抛
/// [TimeoutException]——并且接管那次请求的后续：它晚到的响应立刻经
/// [discardResumableResponse] 取消订阅，不让它带着没读的响应体占着连接。
///
/// 不能用 `opened.timeout(...)`：那只是让调用方不再等，底层请求照旧在跑，晚到的
/// 响应没人 listen，dart:io 的连接一直挂在 client 上（共用 client 的调用方——会话
/// 里的 WebDav 句柄、更新检查——每超时一次就多一条孤儿连接）。取消
/// `HttpClientResponse` 的订阅会销毁这条连接，不回连接池。
///
/// 超时之后那次请求才失败的话，失败没有消费者（调用方已经拿到超时），不再上抛。
Future<ResumableDownloadResponse> awaitResumableResponse(
  Future<ResumableDownloadResponse> opened,
  Duration? firstByteTimeout,
) {
  if (firstByteTimeout == null) return opened;
  final Completer<ResumableDownloadResponse> result =
      Completer<ResumableDownloadResponse>();
  final Timer timer = Timer(firstByteTimeout, () {
    if (result.isCompleted) return;
    result.completeError(
      TimeoutException(
        'no response within $firstByteTimeout',
        firstByteTimeout,
      ),
    );
  });
  opened.then(
    (ResumableDownloadResponse response) {
      if (!result.isCompleted) {
        timer.cancel();
        result.complete(response);
        return;
      }
      unawaited(discardResumableResponse(response));
    },
    onError: (Object error, StackTrace stack) {
      if (result.isCompleted) return;
      timer.cancel();
      result.completeError(error, stack);
    },
  );
  return result.future;
}

/// 丢弃一条不再读的响应：订阅后立刻取消。dart:io 的 `HttpClientResponse` 被取消
/// 订阅时销毁底层连接（不回连接池），所以这也是「断开这次请求」的手段。
Future<void> discardResumableResponse(
  ResumableDownloadResponse response,
) async {
  try {
    await response.stream.listen(null, cancelOnError: true).cancel();
  } catch (_) {
    // best-effort：断连失败不该盖住真正的失败原因。
  }
}

class ResumableDownloader {
  ResumableDownloader({
    required this.url,
    required this.destination,
    required this.partFile,
    required this.open,
    this.expectedSize,
    this.sizeHint,
    this.expectedSha256,
    this.resumeState,
    this.onProgress,
    this.onMeta,
    this.bodyTimeout,
    this.firstByteTimeout,
    this.verifyResponseIntegrity = false,
  });

  final String url;
  final File destination;
  final File partFile;
  final ResumableDownloadOpen open;

  /// 严格体积：下完不等于它就判完整性失败并删掉 `.part`。只给调用方**确知**
  /// 服务端会原样返回的字节数（自家 manifest、已校验的清单）。
  final int? expectedSize;

  /// 仅供进度展示的体积提示：响应既没 Content-Length 也没 Content-Range 总长时
  /// 才拿来当进度分母，**永不参与完整性判定**，也不据它丢弃已有 `.part`。
  ///
  /// 目录/列表里声称的体积（OPDS `<link length>`、网盘列表的 size）属于这一类：
  /// Atom（RFC 4287 §4.2.7.6）明确 `length` 只是 advisory hint，而 Calibre 等
  /// 服务端下载时会把元数据写回 EPUB，实际字节数与目录值必然不同（BUG-2649）。
  final int? sizeHint;
  final String? expectedSha256;
  final ResumableDownloadState? resumeState;
  final ResumableDownloadProgress? onProgress;
  final ResumableDownloadMeta? onMeta;
  final Duration? bodyTimeout;
  final Duration? firstByteTimeout;

  /// 按**响应自己的声明**做整体校验（Sn4fYseBt4，互联包下载用）：
  ///
  /// - 体积：拼完的 `.part` 必须等于 `Content-Range` 总长 / `Content-Length`（206 时
  ///   加上续传起点）。**短了**说明流在中途被干净地关掉了——保留 `.part`、抛
  ///   [HttpException]，下次从这里续上；**长了**说明字节不属于这份表示——删 `.part`
  ///   抛 [ResumableDownloadIntegrityException]。
  /// - 摘要：响应带 `Repr-Digest: sha-256=…`（整份表示的摘要，200 / 206 都带）时，
  ///   拼完后对整份 `.part` 算 SHA-256 比对；不符删 `.part` 抛完整性异常。
  ///
  /// 默认关：第三方服务端（OPDS / 网盘 / 模型仓库）的长度声明不一定可靠
  /// （BUG-2649 一类），只给自家 host 打开。
  final bool verifyResponseIntegrity;

  Future<File> download() async {
    try {
      final int resumeOffset = await _currentPartLength();
      return await _run(resumeOffset: resumeOffset, restarted: false);
    } on Object catch (error, stack) {
      // BUG-5995：握手 / 连接 / 超时异常的文本不含请求地址。原异常类型不变（调用方
      // 按类型分类重试），来源挂在它身上，展示点用 [describeDownloadFailure] 读。
      tagDownloadFailure(
        error,
        DownloadFailureOrigin.fromUrls(<String>[
          url,
        ], fileName: destination.uri.pathSegments.lastOrNull),
      );
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<int> _currentPartLength() async {
    if (!await partFile.exists()) return 0;
    final int length = await partFile.length();
    if (length <= 0) return 0;
    final int? size = expectedSize;
    if (size != null && length >= size) {
      await _deleteFile(partFile);
      return 0;
    }
    return length;
  }

  Future<File> _run({
    required int resumeOffset,
    required bool restarted,
  }) async {
    final Uri uri = Uri.parse(url);
    final bool requestedRange = resumeOffset > 0;
    final Map<String, String> headers = <String, String>{};
    if (requestedRange) {
      headers[HttpHeaders.rangeHeader] = 'bytes=$resumeOffset-';
      final String? ifRange = resumeState?.ifRange;
      if (ifRange != null && ifRange.isNotEmpty) {
        headers[HttpHeaders.ifRangeHeader] = ifRange;
      }
    }

    final ResumableDownloadResponse response = await awaitResumableResponse(
      open(uri, headers),
      firstByteTimeout,
    );

    int writeOffset = resumeOffset;
    // restarted=true 只可能来自本函数因 416 / 坏 Content-Range 的一次自我重入，
    // 那次 resumeOffset 已清成 0，处置就是「从零重下」。
    var outcome = restarted
        ? DownloadResumeOutcome.restartedFromZero
        : DownloadResumeOutcome.none;
    if (requestedRange &&
        response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
        !restarted) {
      await response.stream.drain<void>();
      await _deleteFile(partFile);
      return _run(resumeOffset: 0, restarted: true);
    }

    if (requestedRange && response.statusCode == HttpStatus.partialContent) {
      final int? start = _contentRangeStart(
        response.header(HttpHeaders.contentRangeHeader),
      );
      if (start != resumeOffset) {
        await response.stream.drain<void>();
        await _deleteFile(partFile);
        if (!restarted) return _run(resumeOffset: 0, restarted: true);
        throw HttpException('invalid content-range for resume: $url');
      }
      outcome = DownloadResumeOutcome.resumed;
    } else if (response.statusCode == HttpStatus.ok) {
      if (requestedRange) {
        await _deleteFile(partFile);
        writeOffset = 0;
        outcome = DownloadResumeOutcome.restartedFromZero;
      }
    } else if (response.statusCode != HttpStatus.partialContent) {
      await response.stream.drain<void>();
      throw HttpException('download failed (${response.statusCode}): $url');
    }

    final int? total = _responseTotalSize(response, writeOffset);
    onMeta?.call(
      ResumableDownloadMetaInfo(
        etag: response.header(HttpHeaders.etagHeader),
        lastModified: response.header(HttpHeaders.lastModifiedHeader),
        totalBytes: expectedSize ?? total ?? sizeHint,
        resumeOutcome: outcome,
        writeOffset: writeOffset,
      ),
    );

    final int? knownTotal = expectedSize ?? total ?? sizeHint;
    await _streamToPart(
      response: response,
      writeOffset: writeOffset,
      total: knownTotal,
    );

    await _validateOrThrow();
    if (verifyResponseIntegrity) {
      await _verifyAgainstResponse(
        declaredTotal: total,
        reprDigest: parseReprDigestSha256(response.header(kReprDigestHeader)),
      );
    }
    return _promote();
  }

  Future<void> _streamToPart({
    required ResumableDownloadResponse response,
    required int writeOffset,
    required int? total,
  }) async {
    final IOSink sink = partFile.openWrite(
      mode: writeOffset > 0 ? FileMode.append : FileMode.write,
    );
    int received = writeOffset;
    onProgress?.call(received, total);
    Object? bodyError;
    StackTrace? bodyStack;
    try {
      Stream<List<int>> body = response.stream;
      if (bodyTimeout != null) body = body.timeout(bodyTimeout!);
      await for (final List<int> chunk in body) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
    } catch (e, stack) {
      bodyError = e;
      bodyStack = stack;
    }

    Object? closeError;
    StackTrace? closeStack;
    try {
      await sink.close();
    } catch (e, stack) {
      closeError = e;
      closeStack = stack;
    }

    // openWrite / 落盘错误可能只在 done 上浮（不在 close 上）；await sink.done 把它们
    // 留在被 await 的 download Future 里，而非逃逸到 UncaughtZone。
    Object? doneError;
    StackTrace? doneStack;
    try {
      await sink.done;
    } catch (e, stack) {
      doneError = e;
      doneStack = stack;
    }

    if (bodyError != null) Error.throwWithStackTrace(bodyError, bodyStack!);
    if (closeError != null) Error.throwWithStackTrace(closeError, closeStack!);
    if (doneError != null) Error.throwWithStackTrace(doneError, doneStack!);
  }

  Future<void> _validateOrThrow() async {
    if (!await partFile.exists()) {
      throw const ResumableDownloadIntegrityException('part file missing');
    }
    final int length = await partFile.length();
    if (length <= 0) {
      await _deleteFile(partFile);
      throw const ResumableDownloadIntegrityException('empty download');
    }
    final int? size = expectedSize;
    if (size != null && length != size) {
      await _deleteFile(partFile);
      throw ResumableDownloadIntegrityException(
        'size mismatch: got $length want $size',
      );
    }
    final String? digest = expectedSha256;
    if (digest != null) {
      final String actual = await _sha256OfFile(partFile);
      if (actual != digest) {
        await _deleteFile(partFile);
        throw ResumableDownloadIntegrityException(
          'sha256 mismatch for ${destination.path}',
        );
      }
    }
  }

  Future<void> _verifyAgainstResponse({
    required int? declaredTotal,
    required List<int>? reprDigest,
  }) async {
    final int length = await partFile.length();
    if (declaredTotal != null && length < declaredTotal) {
      // 前缀仍然有效（同一验证器下的字节），留着给下次续传。
      throw HttpException(
        'download truncated: got $length of $declaredTotal bytes',
        uri: Uri.tryParse(url),
      );
    }
    if (declaredTotal != null && length > declaredTotal) {
      await _deleteFile(partFile);
      throw ResumableDownloadIntegrityException(
        'size mismatch: got $length want $declaredTotal',
      );
    }
    if (reprDigest != null) {
      final List<int> actual =
          (await sha256.bind(partFile.openRead()).first).bytes;
      if (!_bytesEqual(actual, reprDigest)) {
        await _deleteFile(partFile);
        throw ResumableDownloadIntegrityException(
          'repr-digest mismatch for ${destination.path}',
        );
      }
    }
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<File> _promote() async {
    await destination.parent.create(recursive: true);
    if (await destination.exists()) await _deleteFile(destination);
    return partFile.rename(destination.path);
  }

  Future<String> _sha256OfFile(File file) async {
    final Digest digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  static int? _responseTotalSize(
    ResumableDownloadResponse response,
    int writeOffset,
  ) {
    final int? contentRangeTotal = _contentRangeTotal(
      response.header(HttpHeaders.contentRangeHeader),
    );
    if (contentRangeTotal != null) return contentRangeTotal;
    final String? lengthText = response.header(HttpHeaders.contentLengthHeader);
    final int? contentLength = _parsePositiveInt(lengthText);
    if (contentLength == null) return null;
    return response.statusCode == HttpStatus.partialContent
        ? writeOffset + contentLength
        : contentLength;
  }

  static int? _contentRangeStart(String? value) {
    final RegExpMatch? match = _contentRangeMatch(value);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  static int? _contentRangeTotal(String? value) {
    final RegExpMatch? match = _contentRangeMatch(value);
    if (match == null) return null;
    final String total = match.group(3)!;
    return total == '*' ? null : int.tryParse(total);
  }

  static RegExpMatch? _contentRangeMatch(String? value) {
    if (value == null) return null;
    return RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$').firstMatch(value.trim());
  }

  static int? _parsePositiveInt(String? value) {
    if (value == null) return null;
    final int? parsed = int.tryParse(value.trim());
    return parsed != null && parsed >= 0 ? parsed : null;
  }

  static Future<void> _deleteFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // best-effort
    }
  }
}

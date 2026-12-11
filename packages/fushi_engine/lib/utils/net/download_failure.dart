/// BUG-5995：下载失败的**来源标注**——失败文案与日志要写出「哪个主机、哪个文件」。
///
/// `HandshakeException` / `SocketException` / `TimeoutException` 的文本不含请求地址，
/// 一个包要从 huggingface.co 与 github.com 两处取文件时，用户与日志都看不出是哪一个主机
/// 失败（BUG-5994 靠逐个域名排查才定位）。以前是每个提示点自己 `'$error'`，于是每个新写
/// 下载 UI 的人都会漏。
///
/// ## 为什么是「标注」而不是「包一层新异常」
///
/// 下载链路上的重试 / 分类逻辑按**原异常类型**判断（`is SocketException`、
/// `on TimeoutException`、`on HttpException`、`ResumableDownloadIntegrityException`
/// 等遍布十几处）。换成新类型会让这些判断静默失效；所以原异常原样抛出，来源挂在
/// [Expando] 上（按对象身份），由 [describeDownloadFailure] 读出。
///
/// ## 用法
///
/// - 下载器层（`ResumableDownloader.download`、`AsrPackAsset.install`）在失败处调
///   [tagDownloadFailure]。
/// - 所有把下载失败展示给用户 / 写日志的地方一律用 [describeDownloadFailure]，不再
///   手写 `'$error'`（`download_failure_surface_guard_test.dart` 守卫了已知的展示点）。
library;

import 'package:meta/meta.dart';

/// 一次失败的下载的来源：尝试过的地址（主源在前，镜像在后）与文件名。
@immutable
class DownloadFailureOrigin {
  const DownloadFailureOrigin({required this.urls, this.fileName});

  /// 从单个地址字符串建；解析不了的串被丢掉。
  factory DownloadFailureOrigin.fromUrls(
    Iterable<String> urls, {
    String? fileName,
  }) => DownloadFailureOrigin(
    urls: <Uri>[
      for (final String u in urls)
        if (Uri.tryParse(u) case final Uri parsed) parsed,
    ],
    fileName: fileName,
  );

  final List<Uri> urls;
  final String? fileName;

  /// 去重后的主机名（保持顺序）。没有主机的地址（`file:`）不计。
  List<String> get hosts {
    final List<String> out = <String>[];
    for (final Uri u in urls) {
      if (u.host.isNotEmpty && !out.contains(u.host)) out.add(u.host);
    }
    return out;
  }

  /// 「host1, host2 · file」；什么都没有时为空串。
  String get label {
    final List<String> parts = <String>[
      if (hosts.isNotEmpty) hosts.join(', '),
      if (fileName != null && fileName!.isNotEmpty) fileName!,
    ];
    return parts.join(' · ');
  }
}

final Expando<DownloadFailureOrigin> _origins = Expando<DownloadFailureOrigin>(
  'downloadFailureOrigin',
);

/// 给 [error] 挂上来源（已有来源时不覆盖：最靠近网络的那一层最准）。字符串 / 数字
/// 这类不能做 [Expando] 键的值静默跳过。
void tagDownloadFailure(Object error, DownloadFailureOrigin origin) {
  if (error is String || error is num || error is bool) return;
  _origins[error] ??= origin;
}

/// [error] 上挂的来源；没挂过为 null。
DownloadFailureOrigin? downloadFailureOriginOf(Object error) {
  if (error is String || error is num || error is bool) return null;
  return _origins[error];
}

/// 展示 / 日志用的失败文本：`'$error'`，挂过来源时后缀 ` [host · file]`。
///
/// 异常文本本身已含该主机时（`HttpException('... $url')`）不重复。
String describeDownloadFailure(Object error) {
  final String text = '$error';
  final DownloadFailureOrigin? origin = downloadFailureOriginOf(error);
  if (origin == null) return text;
  final List<String> missing = <String>[
    for (final String h in origin.hosts)
      if (!text.contains(h)) h,
  ];
  final String file = origin.fileName ?? '';
  final List<String> parts = <String>[
    if (missing.isNotEmpty) missing.join(', '),
    if (file.isNotEmpty && !text.contains(file)) file,
  ];
  return parts.isEmpty ? text : '$text [${parts.join(' · ')}]';
}

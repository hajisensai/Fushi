/// 在线源扩展仓库地址的**唯一**校验入口（漫画 / 视频的 Mihon 仓库与小说的
/// LNReader 仓库共用）。
///
/// 以前两边各写一份：Mihon 走 [normalizeUrlInput]（全角句点 / 表意句号，BUG-1804）
/// 与「明文 http 要显式同意」，LNReader 只有一句 `Uri.tryParse`，全角地址在小说
/// 仓库里照样能落成垃圾 host、http 仓库也不经确认就加上。修复只落在一边，就是
/// 因为没有这一处共用判据（online-host-twin-stacks）。
library;

import 'package:fushi_engine/utils/net/url_input_normalizer.dart';

/// 仓库地址为什么不能用。
enum ExtensionStoreUrlProblem {
  /// 解析不出 host，或 scheme 不是 http(s)。
  invalid,

  /// 明文 http，且调用方没有拿到用户的显式同意。
  insecure,
}

/// [checkExtensionStoreUrl] 的结果：要么是归一化后的 `uri`，要么是 `problem`。
typedef ExtensionStoreUrlCheck = ({
  Uri? uri,
  ExtensionStoreUrlProblem? problem,
});

/// 把用户输入的仓库地址归一化（[normalizeUrlInput]）后校验。
///
/// 只接受 https；http 只有 [allowInsecure]（用户在确认框里点过头）时才放行。
ExtensionStoreUrlCheck checkExtensionStoreUrl(
  String raw, {
  required bool allowInsecure,
}) {
  // 归一化必须在解析之前：全角句点能骗过 hasAuthority，带着
  // `host%EF%BC%8Ecom` 这样的垃圾域名走到网络层，事后补救抓不到它。
  final Uri? uri = Uri.tryParse(normalizeUrlInput(raw));
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
    return (uri: null, problem: ExtensionStoreUrlProblem.invalid);
  }
  if (uri.scheme == 'https') return (uri: uri, problem: null);
  if (uri.scheme == 'http') {
    return allowInsecure
        ? (uri: uri, problem: null)
        : (uri: null, problem: ExtensionStoreUrlProblem.insecure);
  }
  return (uri: null, problem: ExtensionStoreUrlProblem.invalid);
}

/// 地址是不是明文 http（UI 据此弹「信任明文仓库」确认框，判据与
/// [checkExtensionStoreUrl] 同一次归一化）。
bool isInsecureExtensionStoreUrl(String raw) =>
    Uri.tryParse(normalizeUrlInput(raw))?.scheme == 'http';

/// 仓库地址不可用（LNReader 一侧直接抛它；Mihon 一侧映射成自己的错误码）。
class ExtensionStoreUrlException implements Exception {
  const ExtensionStoreUrlException(this.problem, this.input);

  final ExtensionStoreUrlProblem problem;
  final String input;

  @override
  String toString() => switch (problem) {
    ExtensionStoreUrlProblem.invalid =>
      'ExtensionStoreUrlException: invalid repository URL: $input',
    ExtensionStoreUrlProblem.insecure =>
      'ExtensionStoreUrlException: plain-http repository needs explicit '
          'approval: $input',
  };
}

/// [checkExtensionStoreUrl] 的抛异常形态。
Uri requireExtensionStoreUrl(String raw, {required bool allowInsecure}) {
  final ExtensionStoreUrlCheck check = checkExtensionStoreUrl(
    raw,
    allowInsecure: allowInsecure,
  );
  if (check.uri case final Uri uri) return uri;
  throw ExtensionStoreUrlException(check.problem!, raw);
}

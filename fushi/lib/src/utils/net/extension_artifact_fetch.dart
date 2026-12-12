import 'package:fushi/src/utils/net/github_mirrors.dart';
import 'package:fushi_engine/utils/net/extension_store_url.dart';

/// 在线源扩展的仓库索引与产物（Mihon 扩展列表 / APK、LNReader 插件 JS）下载的
/// **唯一**入口：两种宿主共用（online-host-twin-stacks）。
///
/// 在 [fetchWithGitHubMirrors]（直连权威、传输失败才换镜像）之上，把「每个候选
/// 地址都过 [checkExtensionStoreUrl]」收在这里：
///
/// - [allowInsecure] 只能来自**用户确认过的来源仓库地址**（调用方传
///   `isInsecureExtensionStoreUrl(storeIndexUrl)`），绝不能来自产物地址自己的
///   scheme——那等于「因为你是 http 所以允许你走 http」。https 仓库在索引里塞一条
///   http 产物地址，这里直接拒掉；不拒的话无签名的插件 JS 会经明文下载并执行。
/// - 镜像候选同样校验：镜像前缀换了 scheme 也逃不过这一道。
///
/// [validate] 只决定错误形态（Mihon 映射成自己的稳定错误码），判据仍是
/// [checkExtensionStoreUrl]；默认抛 [ExtensionStoreUrlException]。
Future<T> fetchExtensionArtifact<T>(
  Uri url,
  Future<T> Function(Uri candidate) attempt, {
  required bool allowInsecure,
  Uri Function(String raw, {required bool allowInsecure}) validate =
      requireExtensionStoreUrl,
  bool Function()? exhausted,
}) => fetchWithGitHubMirrors<T>(
  validate(url.toString(), allowInsecure: allowInsecure),
  (Uri candidate) =>
      attempt(validate(candidate.toString(), allowInsecure: allowInsecure)),
  exhausted: exhausted,
);

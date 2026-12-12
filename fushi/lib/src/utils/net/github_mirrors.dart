import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// GitHub **直链下载**（raw / release 资产）的公共加速镜像前缀，全仓唯一真相源。
///
/// 谁在用：更新检查/下载（`update_checker_net.dart` 的 `updateCheckProxyPrefixes`
/// 直接等于本常量）、Mihon 扩展仓库索引 / 扩展列表 / APK 拉取
/// （`mihon_extension_store_client.dart`，BUG-1875）。app 运行时**不走**本机命令行
/// 代理，GFW 机器直连 `github.com` 会吃满连接超时，全靠这些镜像兜底。
///
/// 这些公共镜像会不定期轮换/下线（`mirror.ghproxy.com`、`ghproxy.homeboyc.cn` 均因
/// DNS 不再解析被移除，TODO-666），具体哪个通取决于用户机器与时段，故多备几个
/// （BUG-277：单点不可达不该让整轮失败）。
///
/// **只对直链有效（BUG-292 实测）**：它们只代理 `raw.githubusercontent.com` /
/// release 资源下载，对 `api.github.com` JSON API 一律 403 或直接 TLS 失败。凡命中
/// API 的请求别指望镜像能救；[isGitHubDownloadHost] 有意不把 `api.github.com` 算进去。
const List<String> kGitHubMirrorPrefixes = <String>[
  'https://ghfast.top/',
  'https://gh-proxy.com/',
  'https://ghproxy.net/',
  'https://ghproxy.cc/',
  'https://gh.llkk.cc/',
];

/// 用户是否允许走 [kGitHubMirrorPrefixes] 这些第三方加速镜像（设置「网络 → 使用 GitHub
/// 加速镜像」，偏好键 `network_github_mirrors_enabled`，默认开）。
///
/// 进程级读取器，与 `app_proxy.dart` 的 `appUserProxyModeReader` 同一范式：由
/// `PreferencesRepository.loadFromDb()`（偏好变得可读的那一刻）绑定成读偏好的闭包，
/// 设置页改完立刻生效；没绑定的进程（纯测试、无偏好的工具）按默认开处理。
/// 关掉的起因是安全软件（ESET）拦截 ghproxy.cc、用户不愿请求经第三方代理：关闭后
/// 只剩 GitHub 直连与 jsDelivr（[kJsDelivrHosts]，公共 CDN、不是代理）。
bool Function() gitHubMirrorsEnabledReader = _gitHubMirrorsEnabledByDefault;

bool _gitHubMirrorsEnabledByDefault() => true;

/// 此刻真正可用的镜像前缀：用户关掉镜像时为空，否则就是 [kGitHubMirrorPrefixes]。
/// 所有**生成候选**的地方一律读它，不直接遍历 [kGitHubMirrorPrefixes]——那份常量只表示
/// 「哪些前缀算镜像」（[isGitHubMirrorUrl] 分档用），不表示「现在能用哪些」。
List<String> get activeGitHubMirrorPrefixes =>
    gitHubMirrorsEnabledReader() ? kGitHubMirrorPrefixes : const <String>[];

/// [url] 是否是套了 [kGitHubMirrorPrefixes] 的**中转**候选。
///
/// 下载选源分两档（用户 2026-10-18 拍板）：官网 Cloudflare / GitHub 直连是首选档，
/// 中转镜像只在首选档全部连不上时才启用——并发竞速里镜像再快也不许抢首选档。
bool isGitHubMirrorUrl(String url) =>
    kGitHubMirrorPrefixes.any((String prefix) => url.startsWith(prefix));

/// 镜像能代理的 GitHub 下载域。`github.com/<o>/<r>/raw/<ref>/<p>` 会 302 到
/// `raw.githubusercontent.com`，release 资产会 302 到 `objects.githubusercontent.com`
/// / `release-assets.githubusercontent.com`，`codeload.github.com` 是源码归档直链。
/// 不含 `api.github.com`（镜像对它必 403，见 [kGitHubMirrorPrefixes]）。
const Set<String> _kGitHubDownloadHosts = <String>{
  'github.com',
  'raw.githubusercontent.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
  'codeload.github.com',
};

/// [url] 的 host 是否是镜像能代理的 GitHub 下载域（精确匹配、大小写不敏感）。
bool isGitHubDownloadHost(Uri url) =>
    _kGitHubDownloadHosts.contains(url.host.toLowerCase());

/// **纯函数**：为 [url] 生成按优先级排序的候选列表。
///
/// 非 GitHub 下载域 → 只有 [url] 自己。GitHub 下载域 → 直连 [url] 首位（有 VPN /
/// 系统代理时最快、最权威），其后每个 [activeGitHubMirrorPrefixes] 套在 [url] 前（用户
/// 关掉镜像时只剩直连）。直连只出现一次、候选无重复。
List<Uri> gitHubMirrorCandidates(Uri url) {
  if (!isGitHubDownloadHost(url)) return <Uri>[url];
  final String direct = url.toString();
  return <Uri>{
    url,
    for (final String prefix in activeGitHubMirrorPrefixes)
      Uri.parse('$prefix$direct'),
  }.toList(growable: false);
}

/// [error] 是否是「这一跳根本没送到 / 没拿到响应」的传输层失败——只有这种失败才
/// 值得换下一个镜像候选重来。
///
/// - `SocketException`（连接超时 / 拒绝 / DNS 失败）、`TimeoutException`（我们自己的
///   整体超时 / stall 超时）、`TlsException`（TLS 失败；`HandshakeException` 和
///   `CertificateException` 都 implements 它）→ true。
/// - `http.ClientException`：`package:http` 的 `IOClient` 把底层 socket / HTTP 协议
///   错误包成它（其 `_ClientSocketException` 同时 implements `SocketException`）→ true。
/// - 其它——服务端**已经答复**的 HTTP 状态错误、格式错误、业务异常——→ false：换镜像
///   拿到的仍是同一份 404 / 同一份坏数据，回退只会掩盖真正原因。
bool isTransportFailure(Object error) =>
    error is SocketException ||
    error is TimeoutException ||
    error is TlsException ||
    error is http.ClientException;

/// 按 [gitHubMirrorCandidates] 的顺序对 [url] 逐个试 [attempt]，全仓「直连权威、
/// 传输失败才换镜像」的唯一实现（Mihon 仓库 / APK 与 LNReader 仓库 / 插件共用，
/// BUG-1875）。
///
/// - [attempt] 要把「内容可用」的判定也做完（解析 / 格式校验在里面跑）：公共 gh
///   代理限流时常回 200 + 一页 HTML，解析放到外面就等于第一个镜像返 HTML 整轮就结束。
/// - 直连只有 [isTransportFailure] 才轮到镜像；服务端已答复的错误立即抛出。镜像的
///   任何失败都只是「换下一个」。
/// - [exhausted] 返回 true 时不再换镜像（调用方的总时限）。
/// - 全部失败时抛**直连**的原始错误：排在最后的死镜像的 DNS 失败对用户没有诊断价值。
Future<T> fetchWithGitHubMirrors<T>(
  Uri url,
  Future<T> Function(Uri candidate) attempt, {
  bool Function()? exhausted,
}) async {
  Object? directError;
  StackTrace? directStack;
  final List<Uri> candidates = gitHubMirrorCandidates(url);
  for (int index = 0; index < candidates.length; index++) {
    final bool isDirect = index == 0;
    if (!isDirect && (exhausted?.call() ?? false)) break;
    try {
      return await attempt(candidates[index]);
    } on Object catch (error, stack) {
      if (isDirect) {
        if (!isTransportFailure(error)) rethrow;
        directError = error;
        directStack = stack;
      }
    }
  }
  Error.throwWithStackTrace(directError!, directStack!);
}

/// jsDelivr 的独立 CDN 边缘网络（同一 GitHub 仓库内容）。单个边缘节点对某文件
/// 缓存未命中 / 限流 / 抖动时换一个独立网络即可成；中国大陆通常可达。
const List<String> kJsDelivrHosts = <String>[
  'cdn.jsdelivr.net',
  'fastly.jsdelivr.net',
  'gcore.jsdelivr.net',
  'testingcf.jsdelivr.net',
];

/// **纯函数**：GitHub 仓库 [repo]@[ref] 里的文件 [repoPath] 按优先级排序的下载 URL。
///
/// 顺序：① jsDelivr 多 CDN 节点（[kJsDelivrHosts]）→ ② [activeGitHubMirrorPrefixes] 套在
/// raw 直链前（用户关掉镜像时这一档为空）→ ③ `raw.githubusercontent.com` 官方直连兜底。app 运行时下载**不走**
/// 本机命令行代理，中国大陆网络全靠前两档兜底（Anime4K 着色器、推荐字体共用）。
///
/// [viaJsDelivr] 为 false 时跳过 ①：jsDelivr 对体积超过 50MB 的目录整目录 403
/// （例如 google/fonts 的 `ofl/notoserifsc`），对这类路径 ① 必败、只会白等。
/// [repoPath] 原样拼接，调用方负责其中需要的百分号编码（如 `%5Bwght%5D`）。
List<String> gitHubRepoFileUrls(
  String repoPath, {
  required String repo,
  required String ref,
  bool viaJsDelivr = true,
}) {
  final String rawUrl =
      'https://raw.githubusercontent.com/$repo/$ref/$repoPath';
  return <String>[
    if (viaJsDelivr)
      for (final String host in kJsDelivrHosts)
        'https://$host/gh/$repo@$ref/$repoPath',
    for (final String prefix in activeGitHubMirrorPrefixes) '$prefix$rawUrl',
    rawUrl,
  ];
}

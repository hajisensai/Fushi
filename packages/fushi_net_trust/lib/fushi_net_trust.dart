/// 全应用 TLS 信任根与 [HttpClient] 的唯一构造点（BUG-5994）。
///
/// 用法只有两条：
/// * 出站 client 一律 [createTrustedHttpClient]（代理 / 超时等装配在它之上叠，见
///   `fushi_engine` 的 `app_http.dart`）；
/// * 进程 / 根 isolate 入口调一次 [ensureAppTlsTrust]，让本 isolate 里第三方库自己建的
///   默认 client（`http.Client()`、`WebSocket.connect`、Flutter 的 `NetworkImage`……）也
///   用上随包根。
library;

export 'src/app_tls_trust.dart'
    show
        addTrustRootsPem,
        appTlsTrustInstalled,
        createTrustedHttpClient,
        ensureAppTlsTrust;
export 'src/mozilla_roots_snapshot.dart'
    show
        kMozillaRootsAsOf,
        kMozillaRootsCertificateCount,
        kMozillaRootsPem,
        kMozillaRootsSha256,
        kMozillaRootsSourceUrl;

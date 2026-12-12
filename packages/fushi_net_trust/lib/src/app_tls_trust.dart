/// 出站 TLS 的信任根（BUG-5994）。
///
/// ## 根因
///
/// Windows 上 dart:io（BoringSSL）的 `SecurityContext.defaultContext` 只信任启动时从本机
/// 证书存储（`ROOT`）**枚举到**的根：Flutter 引擎与 dart.exe 只导入了 `CertOpenStore` /
/// `CertEnumCertificatesInStore`，没有 `CertGetCertificateChain`，所以没有 Windows 自己
/// 链验证里的「按需下载根证书」（Automatic Root Certificates Update）。Windows 只在它自己的
/// 验证器第一次用到某个根时才把它装进本机存储；平时用 Chrome / Firefox（各带根列表）上网的
/// 机器，本机存储会长期缺主流根——浏览器能开的网站 app 握手失败
/// （`CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate`）。实例：缺
/// `USERTrust ECC Certification Authority` 时 github.com 的全部下载（ASR 的 VAD 文件、
/// Irodori 的 uv）都失败，huggingface 照常。
///
/// ## 修法：随包 Mozilla 根集合，追加进默认上下文，与系统存储并用
///
/// 比较过的另一条路是「Windows 上经 FFI 调 `CertGetCertificateChain` 做系统链验证，在
/// `badCertificateCallback` 里放行系统认可的链」。不取它：
/// * `badCertificateCallback` 只拿得到**叶子**证书，服务端发来的中间证书拿不到，系统链验证
///   只能靠 AIA 现场下载中间证书，不带 AIA 的站点照样失败；
/// * 回调是同步的，链验证要联网取根 / 中间证书时会把调用它的 isolate（常是 UI isolate）
///   卡住数秒；
/// * 回调里得自己补齐主机名、有效期、用途的校验，等于在安全敏感位置重写一遍证书验证；
/// * 只修 Windows：Linux 精简容器（`fushi_server` 常跑在里面）没有 ca-certificates 时同样
///   没有任何根，Android 老系统缺新根（ISRG Root X1）也是同一类问题。
///
/// 随包根是确定的、五端一致、可测的：每个平台的信任集合都是「系统存储 ∪ Mozilla 快照」，
/// 系统存储里的企业根 / 杀软根照旧生效（`setTrustedCertificatesBytes` 是追加）。代价是快照要
/// 跟 Mozilla 列表更新：`tool/update_mozilla_roots.dart` 一条命令重建，快照过期由
/// `test/mozilla_roots_snapshot_test.dart` 判红。
///
/// ## 作用域：每个 isolate 一份
///
/// `SecurityContext.defaultContext` 与本文件的「已装」标记都是 isolate 级静态量。两条路保证
/// 每个发起出站的 isolate 都装上：
/// * [createTrustedHttpClient] 构造前先 [ensureAppTlsTrust]——后台 isolate 经它建 client
///   时自动装好；
/// * 进程 / 根 isolate 入口（app 的 `installEntryPointHostBindings()`、各包 `bin/` 的
///   `main`）调 [ensureAppTlsTrust]——本 isolate 里第三方库自己建的默认 client 也用上。
library;

import 'dart:convert';
import 'dart:io';

import 'mozilla_roots_snapshot.dart';

/// 本 isolate 的 `SecurityContext.defaultContext` 是否已追加随包根。isolate 级静态量：
/// 每个 isolate 各自从 false 开始。
bool _installed = false;

/// 本 isolate 的默认 TLS 上下文是否已装随包根（入口守卫与测试读它）。
bool get appTlsTrustInstalled => _installed;

/// 把 [pem]（一个或多个 PEM 证书，证书块之间允许有说明文字）追加为 [context] 的信任根。
///
/// 追加而不是替换：[context] 原有的根（默认上下文里的系统存储）照旧生效。已在信任集合里的
/// 证书重复加入不报错（系统存储本来就含 Mozilla 列表里的大部分根）。
void addTrustRootsPem(SecurityContext context, String pem) {
  context.setTrustedCertificatesBytes(utf8.encode(pem));
}

/// 本 isolate 第一次调用时把 Mozilla 根快照追加进 `SecurityContext.defaultContext`，之后
/// 直接返回。
///
/// 解析失败（快照坏了）直接抛：那是构建期就该被 `mozilla_roots_snapshot_test.dart` 拦下的
/// 编程错误，吞掉只会让出站在用户机器上换个样子失败。
void ensureAppTlsTrust() {
  if (_installed) return;
  addTrustRootsPem(SecurityContext.defaultContext, kMozillaRootsPem);
  _installed = true;
}

/// 全应用唯一的 [HttpClient] 构造点：构造前确保本 isolate 的默认上下文装好随包根。
///
/// [context] 传自建上下文（互联对端证书钉扎、`SecurityContext(withTrustedRoots: false)`）
/// 时原样使用：那类 client 只认自己钉的证书，不该被追加公共根。
///
/// 代理、连接超时等出口装配不在这里：公网出站走 `fushi_engine` 的 `createAppHttpClient` /
/// `createAppHttpIoClient` / `createAppDio`，它们建在本函数之上；直连本机 / 局域网的登记
/// 链路（见 `outbound_http_discipline_guard_test.dart`）直接调本函数。
HttpClient createTrustedHttpClient({SecurityContext? context}) {
  ensureAppTlsTrust();
  return HttpClient(context: context);
}

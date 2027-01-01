/// 全应用**出站 HTTP 代理**解析层：把「用户机器上正在跑的代理」翻译成
/// [HttpClient.findProxy]。
///
/// 本层原先住在 `update_checker_net.dart`（更新检查库的 part）里，命名与归属都写死成
/// 「更新专用」。但代理是**进程级网络出口策略**，不是更新检查的私有属性：BUG-1348 里
/// 谷歌云盘登录的 token 交换用裸 `http.Client()` 直连 `oauth2.googleapis.com`，在同一台
/// 开着代理的机器上必然 `errno = 121`（信号灯超时）失败——浏览器那半程走系统代理拿到了
/// 授权码，app 这半程走直连换不到 token。part 文件契约禁止 part 内 import，同步层没法
/// 复用它，于是同一台机器上「更新检查能走代理、云同步不能」。
///
/// 故本层提取为**独立库**：代理**怎么解析**（自动 / 直连 / 手动、PAC 降级）
/// 全应用只有这一份实现，接代理的调用方一律 import 这里，不再各自重写一遍优先级。
///
/// **覆盖面（BUG-1498 收敛后）**：出站装配不再是「每个调用点各自记得做」的事。
///   * 公网出站一律经 `utils/net/app_http.dart` 的 [createAppHttpClient] /
///     `createAppHttpIoClient` / `createAppDio`（内部调 [applyAppProxySync]）；
///   * 需要异步现场解析的老调用点（云同步 / 更新检查 / 下载发现）继续用 [applyAppProxy]；
///   * 词典链路经 `utils/net/dictionary_dio.dart` 的工厂钩子（BUG-1493）；
///   * **本机 / 局域网 / 自建服务**（AnkiConnect、Yomitan 端口、Mihon sidecar、互联 peer、
///     qBittorrent WebUI、FTP/SFTP、texthooker WS）**故意不经本层**，并且**即便经了
///     也不会被代理**——见 [isDirectProxyTarget]。
///   * 图片经 `AppHttpImage` / `AppCachedHttpImage`；普通公网 WebDAV 同样经工厂。
///   * 原生播放器经鉴权回环转发，Mihon 经逐 URL 策略回调。
///   * 内置 torrent 引擎保留单独的 P2P 开关，代理下发到 libtorrent session。
///
/// 守卫 `test/tools/outbound_http_discipline_guard_test.dart` 钉死这条纪律：新增裸
/// `HttpClient()` / `http.Client()` / `IOClient()` / `Dio()` 必须登记在案并写明理由。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/platform/desktop/windows_process_query.dart';
import 'package:fushi_engine/utils/net/url_input_normalizer.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/utils/process/system_command.dart';
import 'package:meta/meta.dart';

/// 进程级「用户手填代理」读取器——[applyAppProxy] 不显式传 `userProxy` 时的取值来源。
///
/// 代理是全局网络配置，却存在 `PreferencesRepository` 里，而同步层（`GoogleDriveAuth`
/// 等单例）拿不到 `AppModel`。与其给每条网络调用链穿一路 `userProxy` 参数（穿漏一处就
/// 是一个「这条路不走代理」的暗坑，BUG-1348 正是如此），不如让配置本身有一个进程级
/// 真相源：`AppModel.initialise()` 把它接到偏好上，此后任何调用方 `applyAppProxy(client)`
/// 都自动拿到同一个值。
///
/// 默认返回空串 = 未接（测试 / popup 等精简入口），[applyAppProxy] 据此回退
/// `env > GUI 系统代理 > DIRECT`，与接入前逐字等价。
String Function() appUserProxyReader = () => '';

/// 进程级代理模式的三个合法值。这是**用户意图**的全部值域，[kProxyModeUnresolved]
/// 不在其中——它表示「还没人把偏好接上来」，不是第四种意图。
const String kProxyModeAuto = 'auto';
const String kProxyModeDirect = 'direct';
const String kProxyModeManual = 'manual';

/// 「偏好还没接上」的哨兵。**它表达不了 `direct`**：没接上就意味着这个进程手里根本
/// 没有用户的选择，只能从手填地址反推 auto/manual（见 [_effectiveProxyMode]）。
///
/// 所以真正的修法不是给哨兵编一个更聪明的猜法，而是让「偏好一读出来就接上」——绑定
/// 住在 `PreferencesRepository.loadFromDb()`（偏好值变得可读的那一刻），而不是某一个
/// 调用点。以前只有 `AppModel.initialise()` 绑，弹窗词典进程
/// （`initialiseForDictionaryPopup`，同样读了偏好却没绑）整段生命周期都落在本哨兵上：
/// 选了「直连」的用户在弹窗进程里照样走系统代理，那不是一个空窗口，是一整个会话。
const String kProxyModeUnresolved = 'unresolved';

/// 代理模式读取器。默认 [kProxyModeUnresolved]；[PreferencesRepository.loadFromDb]
/// 一读出偏好就把它接到真值上。
String Function() appUserProxyModeReader = () => kProxyModeUnresolved;

/// 手动 HTTP 代理 **Basic** 认证凭据（Digest 未实现，challenge 时直接放弃而不是
/// 塞一份永远匹配不上的 Basic 凭据进无限重试环）。密码只在代理发起 407 challenge 时交给
/// [HttpClient.addProxyCredentials]，不拼进 URL / 日志 / findProxy 指令。
String Function() appUserProxyUsernameReader = () => '';
String Function() appUserProxyPasswordReader = () => '';

/// 进程级模式是否已经是用户的真实选择（而不是 [kProxyModeUnresolved] 哨兵）。
bool hasResolvedProxyMode() {
  final String mode = appUserProxyModeReader();
  return mode == kProxyModeAuto ||
      mode == kProxyModeDirect ||
      mode == kProxyModeManual;
}

String _effectiveProxyMode(String proxy) {
  if (hasResolvedProxyMode()) return appUserProxyModeReader();
  // 未接线兜底判据必须是「归一得出来」而不是「非空」：设置页历来对非法地址只弹
  // SnackBar 却仍存原串，所以存量里有 `[::1]:7890`（IPv6 不支持）、带路径、带空格
  // 等「存下来了但归一失败」的值。按非空推成 manual，manual 归一失败又硬走 DIRECT
  // = 存量用户升级即全应用断网。旧行为在这种值上是 fail-open（落回 env > 系统代理），
  // 判据换成归一成功与否，与旧短路条件逐字等价。
  return normalizeUserProxyHostPort(proxy) == null
      ? kProxyModeAuto
      : kProxyModeManual;
}

/// 本次请求该按哪个地址、哪个模式出站。[legacyUserProxy] 只在**没有**已解析模式时顶替
/// 进程级地址（旧入口的 `applyAppProxy(client, userProxy: ...)` 语义）；一旦模式接上来，
/// 用户的选择优先，参数被忽略（见 [applyAppProxy] 文档）。
({String mode, String proxy}) _resolveProxyDecision(String? legacyUserProxy) {
  final String proxy = !hasResolvedProxyMode() && legacyUserProxy != null
      ? legacyUserProxy
      : appUserProxyReader();
  return (mode: _effectiveProxyMode(proxy), proxy: proxy);
}

/// 进程级代理裁决的公开读法：此刻生效的模式（[kProxyModeAuto] /
/// [kProxyModeDirect] / [kProxyModeManual]）与手填地址原串。
///
/// 给不走 `HttpClient` 的出站（iOS 系统后台 `URLSession` 等原生传输）用：它们装不上
/// [applyAppProxy] 的 `findProxy` 闭包，只能拿裁决结果自己翻译成平台配置。与
/// [applyAppProxy] 读的是同一份裁决，不另立判据。
({String mode, String proxy}) resolveAppProxyDecision() =>
    _resolveProxyDecision(null);

void _installManualProxyCredentials(
  HttpClient client, {
  String? legacyUserProxy,
}) {
  // 与 findProxy 一样在请求时读取，已有 client 也能响应后来填写的认证配置。
  // 同一 (host, port, scheme, realm) 只交付一次凭据。dart:io 的 retry() 没有深度
  // 计数器：密码错时它会「407 → 移除已用凭据 → 再问回调 → 又加同一份 → retry」
  // 无限打转，请求永不返回、用户只看到转圈。被问第二次就说明上一份被代理拒了。
  final Set<String> attempted = <String>{};
  client.authenticateProxy =
      (String host, int port, String scheme, String? realm) async {
        // 只支持 Basic。塞 Basic 凭据去应付 Digest challenge，findCredentials 永远
        // 匹配不到，同样进无限环。
        if (scheme.toLowerCase() != 'basic') return false;
        final ({String username, String password})? credentials =
            appManualProxyBasicCredentials(
              host,
              port,
              legacyUserProxy: legacyUserProxy,
            );
        if (credentials == null) return false;
        if (!attempted.add('$host:$port|$scheme|${realm ?? ''}')) return false;
        client.addProxyCredentials(
          host,
          port,
          realm ?? '',
          HttpClientBasicCredentials(
            credentials.username,
            credentials.password,
          ),
        );
        return true;
      };
}

/// 手填代理的 Basic 凭据：此刻是手动模式、填了用户名、且 [host]:[port] 正是手填的那个
/// 代理时返回；否则 null（自动 / 直连模式、没填用户名、问的是别的代理）。
///
/// [HttpClient] 经 `authenticateProxy` 用它；自己发 `CONNECT` 建隧道的调用方（联网搜索
/// 抓页按已校验地址建连，`web_search.dart`）也用它，凭据判据只有这一份。
({String username, String password})? appManualProxyBasicCredentials(
  String host,
  int port, {
  String? legacyUserProxy,
}) {
  final ({String mode, String proxy}) decision = _resolveProxyDecision(
    legacyUserProxy,
  );
  if (decision.mode != kProxyModeManual) return null;
  final String username = appUserProxyUsernameReader();
  if (username.isEmpty) return null;
  final String? endpoint = normalizeUserProxyHostPort(decision.proxy);
  if (endpoint == null ||
      endpoint.toLowerCase() != '$host:$port'.toLowerCase()) {
    return null;
  }
  return (username: username, password: appUserProxyPasswordReader());
}

/// **纯函数（TODO-871/862）**：把用户手填的「自定义更新代理」原始串归一成
/// `host:port`，非法返 null。自动模式不调用本函数；手动模式非法时安全直连，
/// 不会暗中改走机器上的另一个代理。
///
/// 规则：trim → 剥可选 `http://` / `https://` 前缀 → 校验 `host:port`：
/// * host = IPv4（四段 0-255）或主机名（字母数字 + `.` + `-`，至少一个非空标签）。
/// * port = 纯数字、范围 1-65535。
///
/// **【必改④】IPv6 字面量**（`[::1]:7890`，含方括号 / 多个冒号）本期**不支持**→ 直接返
/// null。空串 / 缺端口 / 非数字端口 / `0` / `70000` / 带路径 → null。
///
/// 公开（非 @visibleForTesting）：除测试外，设置页输入框也实时调用它做格式校验
/// （`settings_schema_system.dart`），故是真实生产 API。
String? normalizeUserProxyHostPort(String raw) {
  // 先折全角：下面按 `://` `/` `:` 逐段拆，全角标点会让 scheme 剥不掉、
  // host 与 port 也分不开，最终整串被判非法（BUG-1807）。
  String value = normalizeUrlInput(raw);
  if (value.isEmpty) return null;
  // 剥可选 scheme 前缀（大小写不敏感）。
  for (final String scheme in const <String>['https://', 'http://']) {
    if (value.toLowerCase().startsWith(scheme)) {
      value = value.substring(scheme.length).trim();
      break;
    }
  }
  if (value.isEmpty) return null;
  // 带路径 / query / fragment 一律不接受（host:port 之外的内容）。
  if (value.contains('/') || value.contains('?') || value.contains('#')) {
    return null;
  }
  // IPv6 字面量（方括号或多于一个冒号）本期不支持 → null（【必改④】）。
  if (value.contains('[') || value.contains(']')) return null;
  final int firstColon = value.indexOf(':');
  if (firstColon < 0) return null; // 缺端口。
  if (value.indexOf(':', firstColon + 1) >= 0) return null; // 多冒号（疑似 IPv6）。
  final String host = value.substring(0, firstColon);
  final String portText = value.substring(firstColon + 1);
  if (host.isEmpty || portText.isEmpty) return null;
  if (!_isValidProxyHost(host)) return null;
  final int? port = int.tryParse(portText);
  if (port == null || port < 1 || port > 65535) return null;
  return '$host:$port';
}

/// 校验 [host] 是否为合法 IPv4 或主机名（normalizeUserProxyHostPort 内部用）。
bool _isValidProxyHost(String host) {
  // IPv4：四段、每段 0-255。
  final RegExpMatch? ipv4 = RegExp(
    r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$',
  ).firstMatch(host);
  if (ipv4 != null) {
    for (int i = 1; i <= 4; i++) {
      final int seg = int.parse(ipv4.group(i)!);
      if (seg > 255) return false;
    }
    return true;
  }
  // 主机名：点分标签，每段字母数字或内部连字符，不以 `-` 起止。
  final RegExp label = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$');
  final List<String> parts = host.split('.');
  for (final String part in parts) {
    if (part.isEmpty) return false;
    if (!label.hasMatch(part)) return false;
  }
  return true;
}

/// **根因修复（TODO-384 第二轮）**：让更新检查/下载用的 [HttpClient] 走用户机器上
/// 正在运行的系统/环境代理。
///
/// 背景：BUG-292 已查明纯 GFW（直连 `api.github.com` 被切、公共 gh 代理又不代理 API）
/// 环境下检查注定失败，唯一出路是「经用户自己的代理出口直连 API」。但**裸 `HttpClient()`
/// 默认不设 `findProxy`，连环境变量代理都不读**，所以即便用户开着 clash/v2ray，更新请求
/// 仍走直连被切——这是真正可修的结构性缺口。
///
/// Dart 的 `HttpClient.findProxyFromEnvironment` **只读环境变量**（`HTTPS_PROXY` /
/// `HTTP_PROXY` / `NO_PROXY`，大小写均认），**不读 Windows 注册表 / macOS / Linux GUI 系统
/// 代理设置**（已实测 + 官方文档确认）。因此：
///   * 所有平台：合并 `Platform.environment`，覆盖「代理 app 导出了 env 变量」「用户手动
///     `set HTTPS_PROXY` 后启动」等场景。
///   * Windows：clash/v2ray 的「系统代理」模式只写注册表
///     `HKCU\...\Internet Settings\ProxyServer`，env 变量为空 → 额外读注册表并把它注入
///     environment map（见 [resolveWindowsSystemProxyEnvironment]）。
///   * macOS：GUI「网络偏好设置 → 代理」写在系统配置（`scutil --proxy` 可读），env 为空 →
///     读 scutil 注入（见 [resolveMacSystemProxyEnvironment]）。
///   * Linux：GNOME「网络 → 网络代理」写在 GSettings（`gsettings get org.gnome.system.proxy`
///     可读），env 为空 → 读 gsettings 注入（见 [resolveLinuxSystemProxyEnvironment]）。
///
/// **统一优先级（TODO-704 硬规则）**：`env > GUI 系统代理 > DIRECT`。三平台共用同一个
/// `hasEnvProxy` 闸门——用户显式 set 的 env 代理不该被任何 GUI 系统代理覆盖；仅当 env 未给
/// 代理时才按平台读 GUI 系统代理。GUI 也无 / 命中 PAC / 读取异常 → environment 不含代理键，
/// `findProxyFromEnvironment` 自然返回 `DIRECT`，等价原「裸 HttpClient 直连」——**不破坏现有
/// 逐镜像回退**。
///
/// **PAC 降级**：mac/Linux GUI 配成 PAC（自动代理）时，本实现**不解析/执行 PAC 脚本**，明确
/// 降级直连（DIRECT）并打 debug 日志（见 [resolveMacSystemProxyEnvironment] /
/// [resolveLinuxSystemProxyEnvironment]）。
///
/// [userProxy] 省略时取进程级真相源 [appUserProxyReader]（见其文档：全局配置不该靠逐条
/// 调用链穿参，穿漏一处就是一条不走代理的暗路）。
///
/// ⚠️ BUG-1980 起进程级模式一旦已解析（[hasResolvedProxyMode]，偏好一装载即恒成立），
/// [userProxy] **会被完全忽略**——它只在还没接上偏好的精简入口/旧测试里还起作用。
/// 生产的三个调用点传的都是同一个 `updateCustomProxy`，行为等价；但别再指望用这个
/// 参数「给某个 client 单独指定一个代理」，那会被静默吞掉。
///
/// 本函数与 [applyAppProxySync] 走**同一条**装配路（[_installAppProxy]），唯一差别是
/// 自动模式下这里先 await 一次 [primeAppProxy]，保证装配时缓存是此刻的系统代理。
Future<void> applyAppProxy(HttpClient client, {String? userProxy}) async {
  final String? trimmed = userProxy?.trim();
  final String? legacyUserProxy =
      !hasResolvedProxyMode() && trimmed != null && trimmed.isNotEmpty
      ? trimmed
      : null;
  // 自动模式那一格要的是**此刻**的平台 GUI 系统代理，故先刷新一次进程级缓存。以前这里
  // 把现场解析结果烘焙进闭包（`systemEnvOverride`），长寿 client 就永远停在建它那一刻的
  // 系统代理上（#1514 的同一类问题）；现在闭包读的是会按有效期刷新的缓存。非自动模式
  // 不解析：省掉 `scutil` / `gsettings` 子进程，而且这一格反正不会被查到。
  if (_resolveProxyDecision(legacyUserProxy).mode == kProxyModeAuto) {
    await primeAppProxy();
  }
  _installAppProxy(client, legacyUserProxy: legacyUserProxy);
}

/// **唯一装配路**（两个入口共用）：装一个**请求时求值**的 `findProxy` 闭包 + 凭据钩子。
///
/// 「请求时求值」是这次收敛的关键。异步入口以前把模式裁决**烘焙**进闭包、并且只在
/// manual 分支里装凭据钩子：用户在 auto 模式下建好的 client，之后改成 manual，那些
/// client 既不会改走手填代理、也永远拿不到 407 应答。两个装配点从此不可能给出不同答案。
void _installAppProxy(HttpClient client, {String? legacyUserProxy}) {
  client.findProxy = (Uri uri) =>
      resolveAppProxyDirective(uri, legacyUserProxy: legacyUserProxy);
  _installManualProxyCredentials(client, legacyUserProxy: legacyUserProxy);
}

/// app 把继承来的 `no_proxy` 从进程环境移走之后存放它的变量（进程内的 libmpv 会按
/// `no_proxy` 绕开应用内中继，见 app 侧 `inherited_proxy_bypass.dart`）。
const String kInheritedNoProxyVariable = 'FUSHI_INHERITED_NO_PROXY';

/// [environment] 里用户设的绕过规则；两种拼写都有时小写优先，与
/// [HttpClient.findProxyFromEnvironment] 一致。没设 → null。
String? inheritedNoProxy(Map<String, String> environment) =>
    environment['no_proxy'] ?? environment['NO_PROXY'];

/// 代理裁决用的环境：[environment] 的副本，被移走的绕过规则放回 `no_proxy`。移走之后才
/// 起的 isolate 读到的是改过的进程环境，只有经这里才看得到用户的规则。
Map<String, String> appProxyEnvironment(Map<String, String> environment) {
  final String? moved = environment[kInheritedNoProxyVariable];
  return <String, String>{
    ...environment,
    if (moved != null && inheritedNoProxy(environment) == null)
      'no_proxy': moved,
  };
}

/// env 里有没有给代理（`https_proxy` / `http_proxy`，大小写不敏感）。
bool _hasEnvProxy(Map<String, String> environment) =>
    environment.keys.any((String k) {
      final String lower = k.toLowerCase();
      return lower == 'https_proxy' || lower == 'http_proxy';
    });

/// 纯函数：Android `ProxyInfo`（host / port / exclusionList）→ environment 片段。
///
/// host 为空或 port 不在 1..65535 → 空 map（= 系统没配代理）。`exclusionList` 是
/// 逗号分隔的主机模式（`localhost,*.lan`），换成 `no_proxy` 的后缀写法（`*.lan` →
/// `.lan`）；本机 / 局域网目标另有 [isDirectProxyTarget] 闸门兜底。
Map<String, String> androidSystemProxyEnvironment({
  required String? host,
  required int? port,
  String? exclusionList,
}) {
  final String h = host?.trim() ?? '';
  if (h.isEmpty || port == null || port <= 0 || port > 65535) {
    return const <String, String>{};
  }
  final String hostPort = h.contains(':') && !h.startsWith('[')
      ? '[$h]:$port'
      : '$h:$port';
  final Map<String, String> env = _buildProxyEnv(
    https: hostPort,
    http: hostPort,
  );
  final List<String> noProxy = <String>[
    for (final String raw in (exclusionList ?? '').split(RegExp('[,|]')))
      if (raw.trim().isNotEmpty)
        raw.trim().startsWith('*.') ? raw.trim().substring(1) : raw.trim(),
  ];
  if (noProxy.isNotEmpty) env['no_proxy'] = noProxy.join(',');
  return env;
}

/// 按平台读 GUI 系统代理（Windows 注册表 / macOS scutil / Linux gsettings /
/// 移动端经宿主装配的平台通道，[EngineHostBindings.platformSystemProxyReader]）。读不到返回空 map。
///
/// 移动端的读取器为什么要宿主给：Android 的 Wi-Fi「代理：手动」只进 `ConnectivityManager` / JVM
/// 系统属性，Dart `HttpClient` 不认它。没接这个槽位，自动模式在 Android 上恒为 DIRECT——WebView
/// （走系统代理）能打开 YouTube，而同一台设备上 Dart 侧的 YouTube 解析、刮削、字幕下载一律直连超时。
Future<Map<String, String>> resolveSystemProxyEnvironment() async {
  if (Platform.isWindows) return readWindowsSystemProxyEnvironmentSync();
  if (Platform.isMacOS) return resolveMacSystemProxyEnvironment();
  if (Platform.isLinux) return resolveLinuxSystemProxyEnvironment();
  final PlatformSystemProxyReader? reader =
      engineHostBindings.platformSystemProxyReader.valueOrNull;
  if (reader == null) return const <String, String>{};
  try {
    return await reader();
  } catch (e) {
    // 约定不抛（与桌面各 resolve* 一致）：读取失败 = 不补系统代理。
    fushiDebugPrint('[AppProxy] platform system proxy read failed: $e');
    return const <String, String>{};
  }
}

// ---------------------------------------------------------------------------
// 同步装配路径（BUG-1498）
// ---------------------------------------------------------------------------
//
// 为什么必须有一条同步路：全仓 40+ 个出站点的形态都是构造函数初始化列表里的
// `client ?? http.Client()`（刮削 / 弹幕 / 字幕 / 封面 / 发音源……）。初始化列表里
// **不能 await**，而 [applyAppProxy] 是异步的（要跑 `reg query` / `scutil` /
// `gsettings`）。这正是「代理层存在、却有 40 条链路绕过它」的结构性成因——不是谁忘了，
// 是那个形状根本接不上。
//
// 解法是把「异步的那一半」搬到进程启动时做一次：`AppModel.initialise()` 调
// [primeAppProxy] 缓存平台 GUI 系统代理解析结果，此后 [applyAppProxySync] 纯同步装配。
// 用户在设置页改了手填代理不受影响，因为 `findProxy` 是**请求时**才调的闭包，每次都
// 重读 [appUserProxyReader]。
//
// **系统代理不是「一次解析足够」的（#1514）**：FlClash / Clash 这类软件在用户点「系统
// 代理」的那一刻才写注册表，Fushi 比代理软件先启动、或用户中途才开系统代理，是常态而
// 不是边角。缓存只在启动时读一次，自动模式就整个进程生命周期直连——浏览器扩展 YouTube
// 制卡 `/api/mine` 取 manifest 在墙内全部超时，用户手填同一个地址就好了。所以缓存带有效
// 期，过期后按平台能力刷新（见 [_currentSystemProxyEnv]）。

/// Windows 系统代理缓存的有效期。注册表读取是同步 FFI（两次 `RegGetValueW`，微秒级），
/// 过期后在请求线程上直接现读，**过期后的第一个请求就拿到新值**；有效期只是给高频
/// `findProxy` 限流，不是延迟掩盖。
const Duration kSyncSystemProxyRefreshInterval = Duration(seconds: 5);

/// macOS / Linux 系统代理缓存的有效期。那边要起 `scutil` / `gsettings` 子进程，而
/// `findProxy` 是同步回调不能等：过期时后台刷新一次、本次仍用旧值，下一个请求起生效。
/// 间隔取长一些，避免持续出站时每几秒起一个子进程。
const Duration kAsyncSystemProxyRefreshInterval = Duration(seconds: 30);

/// 平台 GUI 系统代理解析结果的进程级缓存。null = 还没 prime 过。
Map<String, String>? _cachedSystemProxyEnv;

/// [_cachedSystemProxyEnv] 的读取时刻（取自 [_systemProxyClock]）。
DateTime? _cachedSystemProxyEnvAt;

/// 正在进行的后台刷新（macOS / Linux），防止同一过期窗口里重复起子进程。
Future<void>? _systemProxyRefreshInFlight;

/// 缓存代次：测试重置 / 注入后，还没回来的旧后台刷新不得覆盖新状态。
int _systemProxyGeneration = 0;

/// 同步读取器：本平台能在请求线程上现读系统代理时非 null（目前只有 Windows）。
Map<String, String> Function()? _systemProxySyncReader =
    _defaultSystemProxySyncReader();

/// 异步读取器：[primeAppProxy] 与 macOS / Linux 后台刷新用。
Future<Map<String, String>> Function() _systemProxyAsyncReader =
    resolveSystemProxyEnvironment;

DateTime Function() _systemProxyClock = DateTime.now;

Map<String, String> Function()? _defaultSystemProxySyncReader() =>
    Platform.isWindows ? readWindowsSystemProxyEnvironmentSync : null;

void _storeSystemProxyEnv(Map<String, String> env) {
  _cachedSystemProxyEnv = Map<String, String>.of(env);
  _cachedSystemProxyEnvAt = _systemProxyClock();
}

/// 预解析并缓存平台 GUI 系统代理，供 [applyAppProxySync] 同步取用。
///
/// 在 `AppModel.initialise()` 里调一次即可；此后缓存按有效期自动刷新（见
/// [_currentSystemProxyEnv]），重复调用则立即按当前系统设置刷新。解析失败按各
/// `resolve*` 的约定返回空 map（= 不补代理），绝不抛。
Future<void> primeAppProxy() async {
  final int generation = _systemProxyGeneration;
  final Map<String, String> env = await _systemProxyAsyncReader();
  if (generation != _systemProxyGeneration) return;
  _storeSystemProxyEnv(env);
}

/// 自动模式那一格此刻该用的 GUI 系统代理。
///
/// * 没 prime 过（精简入口 / 测试没选择解析系统代理）→ 空，与引入缓存前逐字等价；
/// * 有同步读取器（Windows）且缓存过期 → 现读并回写，本次请求就用新值；
/// * 否则（macOS / Linux）缓存过期 → 后台刷新，本次用旧值。
Map<String, String> _currentSystemProxyEnv() {
  final Map<String, String>? cached = _cachedSystemProxyEnv;
  if (cached == null) return const <String, String>{};
  final DateTime now = _systemProxyClock();
  final Duration age = now.difference(_cachedSystemProxyEnvAt ?? now);
  final Map<String, String> Function()? syncReader = _systemProxySyncReader;
  if (syncReader != null) {
    if (age < kSyncSystemProxyRefreshInterval) return cached;
    final Map<String, String> fresh = syncReader();
    _storeSystemProxyEnv(fresh);
    return _cachedSystemProxyEnv!;
  }
  if (age >= kAsyncSystemProxyRefreshInterval) {
    _refreshSystemProxyInBackground();
  }
  return cached;
}

void _refreshSystemProxyInBackground() {
  if (_systemProxyRefreshInFlight != null) return;
  final int generation = _systemProxyGeneration;
  _systemProxyRefreshInFlight = _systemProxyAsyncReader()
      .then(
        (Map<String, String> env) {
          if (generation == _systemProxyGeneration) _storeSystemProxyEnv(env);
        },
        onError: (Object e) {
          // 各 resolve* 约定不抛；真抛了就保留旧缓存、不更新时刻，下个请求再试。
          fushiDebugPrint('[AppProxy] refresh system proxy failed: $e');
        },
      )
      .whenComplete(() {
        if (generation == _systemProxyGeneration) {
          _systemProxyRefreshInFlight = null;
        }
      });
}

/// 重置 GUI 系统代理缓存与读取源（测试用；生产上重新 [primeAppProxy] 即可）。
@visibleForTesting
void resetAppProxyCacheForTest() {
  _systemProxyGeneration++;
  _cachedSystemProxyEnv = null;
  _cachedSystemProxyEnvAt = null;
  _systemProxyRefreshInFlight = null;
  _systemProxySyncReader = _defaultSystemProxySyncReader();
  _systemProxyAsyncReader = resolveSystemProxyEnvironment;
  _systemProxyClock = DateTime.now;
}

/// 覆盖 GUI 系统代理缓存（测试用：本机跑不出目标平台的 GUI 代理，只能注入）。
/// 注入值的读取时刻记为当前 [_systemProxyClock]，在有效期内原样生效。
@visibleForTesting
void debugSetCachedSystemProxyEnv(Map<String, String>? env) {
  _systemProxyGeneration++;
  _systemProxyRefreshInFlight = null;
  if (env == null) {
    _cachedSystemProxyEnv = null;
    _cachedSystemProxyEnvAt = null;
  } else {
    _storeSystemProxyEnv(env);
  }
}

/// 替换系统代理的读取源与时钟（测试用），[resetAppProxyCacheForTest] 还原。
///
/// [syncReader] 为 null 模拟 macOS / Linux（只能后台刷新）；[asyncReader] 省略时
/// 取 [syncReader] 的结果（都没有则为空 map）。
@visibleForTesting
void debugSetSystemProxySourceForTest({
  required Map<String, String> Function()? syncReader,
  Future<Map<String, String>> Function()? asyncReader,
  DateTime Function()? clock,
}) {
  _systemProxySyncReader = syncReader;
  _systemProxyAsyncReader =
      asyncReader ?? () async => syncReader?.call() ?? const <String, String>{};
  _systemProxyClock = clock ?? DateTime.now;
}

/// **同步版** [applyAppProxy]：装一个请求时才求值的 `findProxy` 闭包。
///
/// 优先级与异步版逐字一致（本机/局域网直连 > 模式裁决 > 自动模式的 env/系统代理），
/// GUI 系统代理那一格取自 [primeAppProxy] 缓存（按有效期刷新）。
/// **没 prime 过时该格为空**，于是退化成 `env > DIRECT`——与本函数存在之前那些裸
/// `HttpClient()` 相比只多不少，绝不会更坏。
void applyAppProxySync(HttpClient client) => _installAppProxy(client);

/// **纯查表**：一个 URI 该走什么出口。[applyAppProxySync] 装进 `findProxy` 的就是它。
///
/// 公开（非 `@visibleForTesting`）是因为它是这条纪律的可断言表面：守卫与单测要能直接
/// 问「AnkiConnect / 局域网 peer 会不会被代理」，而不是去 mock 一个 HttpClient。
String resolveAppProxyDirective(
  Uri uri, {
  String? legacyUserProxy,
  Map<String, String>? systemEnvOverride,
}) {
  if (isDirectProxyTarget(uri.host)) return 'DIRECT';
  final ({String mode, String proxy}) decision = _resolveProxyDecision(
    legacyUserProxy,
  );
  if (decision.mode == kProxyModeDirect) return 'DIRECT';
  // 手动模式不参与 env>GUI>DIRECT 排序，消除「手填 vs 系统代理」覆盖顺序不确定
  // （TODO-871/862）；normalize 失败时明确直连，不偷用 env/系统代理。
  if (decision.mode == kProxyModeManual) {
    final String? normalizedUserProxy = normalizeUserProxyHostPort(
      decision.proxy,
    );
    return normalizedUserProxy == null
        ? 'DIRECT'
        : 'PROXY $normalizedUserProxy';
  }
  final Map<String, String> environment = appProxyEnvironment(
    Platform.environment,
  );
  // env 变量优先：用户显式 set 的不该被 GUI 系统代理覆盖。仅当 env 没给代理时才补 GUI
  // 系统代理——调用方显式给的那一份优先，否则取 [primeAppProxy] 缓存（TODO-704），
  // 缓存过期按平台刷新（#1514）。
  if (!_hasEnvProxy(environment)) {
    environment.addAll(systemEnvOverride ?? _currentSystemProxyEnv());
  }
  return HttpClient.findProxyFromEnvironment(uri, environment: environment);
}

/// 从 `findProxy` 指令串取第一个 `PROXY host:port`；`DIRECT` / 空 → null。
///
/// `HttpClient.findProxyFromEnvironment` 可能给出 `PROXY a:1; PROXY b:2; DIRECT`
/// 这种链，HttpClient 自己会逐个尝试；不是 HttpClient 的消费方（内置 torrent
/// 引擎）只能拿一个，取第一个即与 HttpClient 的首选一致。
String? proxyHostPortFromDirective(String directive) {
  for (final String part in directive.split(';')) {
    final String p = part.trim();
    if (p.length > 6 && p.substring(0, 6).toUpperCase() == 'PROXY ') {
      final String hostPort = p.substring(6).trim();
      if (hostPort.isNotEmpty) return hostPort;
    }
  }
  return null;
}

/// app 此刻会给**公网目标**用的代理 `host:port`，直连 → null。与
/// [resolveAppProxyDirective] 同一份模式裁决，只是把
/// 「按 URI 给指令」折成「一个出口」，供装不进 `findProxy` 的消费方（内置
/// torrent 引擎的 libtorrent session）取用。探针 URI 是任意公网主机——只要不
/// 落进 [isDirectProxyTarget] 的本机/局域网闸门，任何公网 host 得到的答案都一样。
String? resolveAppProxyHostPort() =>
    proxyHostPortFromDirective(resolveAppProxyDirective(_kPublicProbeUri));

/// Credentials for the currently selected manual proxy, never for a direct
/// target or an environment/system proxy. Native clients ask at request time.
({String username, String password})? resolveAppProxyCredentials(Uri uri) {
  final ({String mode, String proxy}) decision = _resolveProxyDecision(null);
  if (decision.mode != kProxyModeManual) return null;
  final String? endpoint = normalizeUserProxyHostPort(decision.proxy);
  if (endpoint == null || resolveAppProxyDirective(uri) != 'PROXY $endpoint') {
    return null;
  }
  final String username = appUserProxyUsernameReader();
  if (username.isEmpty) return null;
  return (username: username, password: appUserProxyPasswordReader());
}

/// 给**只吃一个代理 URL** 的外部 HTTP 客户端（制卡 / 导出用的 ffmpeg `-http_proxy`）
/// 翻译同一份代理裁决：[uri] 该走的 HTTP 代理，形如 `http://[user:pass@]host:port`；
/// 直连 → `proxyUrl == null`。
///
/// 反馈 vhW6OpRy2H：浏览器扩展 YouTube 制卡时，句子音频先经 Dart（已接本层）按 range
/// 物化，失败再由 ffmpeg 直接读 googlevideo——而 ffmpeg 那一程从来不知道 app 的代理设置，
/// 用户在 app 里配好的代理只覆盖了一半，墙内 / 网络受限时两程一起失败，整张卡中止。
/// 这里不另立判据：地址取 [resolveAppProxyDirective] 的首选 `PROXY`，凭据取
/// [resolveAppProxyCredentials]（只有手动模式有），与 Dart 出站逐 URI 同答案（本机 /
/// 局域网、`no_proxy`、直连模式一律直连）。用户名密码按 URL userinfo 百分号编码，
/// ffmpeg 的 httpauth 会先解码再做 Basic。
///
/// **SOCKS 不假装支持**：本层的裁决本身只有 HTTP 代理（Dart `HttpClient` 不会 SOCKS，
/// 手动模式也只收 `host:port` 的 HTTP 代理）。唯一能混进 SOCKS 的是自动模式下用户自己
/// 设的环境变量（`https_proxy=socks5://…`）——Dart 会剥掉 scheme 当 HTTP 代理用，ffmpeg
/// 的 `-http_proxy` 只认 `http://`。这种情况返回 `socksUnsupported=true`、不给 URL，由调用方
/// 记诊断并直连，而不是把一个 SOCKS 端点当 HTTP 代理塞给 ffmpeg 换来一个更难懂的错误。
({String? proxyUrl, bool socksUnsupported}) resolveAppProxyUrlForExternalClient(
  Uri uri,
) {
  final String? hostPort = proxyHostPortFromDirective(
    resolveAppProxyDirective(uri),
  );
  if (hostPort == null) return (proxyUrl: null, socksUnsupported: false);
  if (_resolveProxyDecision(null).mode == kProxyModeAuto &&
      envProxySchemeIsSocks(uri, Platform.environment)) {
    return (proxyUrl: null, socksUnsupported: true);
  }
  final ({String username, String password})? credentials =
      resolveAppProxyCredentials(uri);
  final String userInfo = credentials == null
      ? ''
      : '${Uri.encodeComponent(credentials.username)}:'
            '${Uri.encodeComponent(credentials.password)}@';
  return (proxyUrl: 'http://$userInfo$hostPort', socksUnsupported: false);
}

/// 自动模式下 Dart 会为 [uri] 采用的那条环境变量代理是不是 SOCKS（`socks://` /
/// `socks4://` / `socks5://` / `socks5h://`）。查找顺序与
/// `HttpClient.findProxyFromEnvironment` 一致：http 目标看 `http_proxy` / `HTTP_PROXY`，
/// https 目标看 `https_proxy` / `HTTPS_PROXY`。
@visibleForTesting
bool envProxySchemeIsSocks(Uri uri, Map<String, String> environment) {
  final List<String> keys = uri.scheme == 'https'
      ? const <String>['https_proxy', 'HTTPS_PROXY']
      : const <String>['http_proxy', 'HTTP_PROXY'];
  for (final String key in keys) {
    final String value = (environment[key] ?? '').trim();
    if (value.isEmpty) continue;
    return value.toLowerCase().startsWith('socks');
  }
  return false;
}

final Uri _kPublicProbeUri = Uri.parse('https://example.com/');

/// P2P（torrent）传输该用的代理：开关关 → null（直连，**默认**）；开 → 与
/// 其它公网出站同一个出口。这是 AppModel 下发给内置引擎的唯一入口，开关的
/// 语义（默认直连、开了才跟全局）钉在这一个函数上。
String? resolveP2pProxyHostPort({required bool enabled}) =>
    enabled ? resolveAppProxyHostPort() : null;

/// **本机 / 局域网直连闸门**：这些目标经 HTTP 代理只会更坏，甚至直接把功能打断。
///
/// 这不是「优化」，是一条硬正确性约束。实测（`HttpClient.findProxyFromEnvironment`，
/// environment 里给了 `http_proxy`）：
/// ```text
/// http://127.0.0.1:8765/      -> PROXY 1.2.3.4:8080
/// http://localhost:8765/      -> PROXY 1.2.3.4:8080
/// http://192.168.1.34:5000/   -> PROXY 1.2.3.4:8080
/// http://fushi-pc.local:8080 -> PROXY 1.2.3.4:8080
/// ```
/// Dart **不做任何隐式 loopback bypass**（浏览器和 Windows 的 `ProxyOverride`
/// 默认值 `<local>` 都做），`no_proxy` 也只在用户自己设了才有；而 Windows 系统代理是从
/// 注册表 `ProxyServer` 读的，`ProxyOverride` 压根没被读进来。用户手填代理那条分支更极端
/// ——它无条件返回 `PROXY host:port`，连 `no_proxy` 都不过。
///
/// 于是「把某条链路接进代理层」在本仓一直是个危险动作：AnkiConnect（`127.0.0.1:8765`）、
/// Yomitan 本地端口、Mihon sidecar、桌面 OAuth 回环回调（BUG-1348 的原始症状之一）、
/// 互联局域网 peer、qBittorrent WebUI、自建 WebDAV，任何一条被卷进去都是功能当场坏掉。
/// 把闸门放在**解析层**而不是每个调用点，这个风险就一次性消失了：接不接代理不再需要
/// 逐点判断「它会不会打到本机」。
///
/// 覆盖（与 Windows `<local>` / 常见 `no_proxy` 默认值对齐）：
/// * `localhost` / `*.localhost`（RFC 6761）、`*.local`（mDNS——互联 peer 发现用 Bonsoir
///   广播的正是这种名字）；
/// * IPv4：`127.0.0.0/8`、`0.0.0.0`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、
///   `169.254.0.0/16`（link-local）；
/// * IPv6：`::1`、`::`、`fc00::/7`（ULA）、`fe80::/10`（link-local）。
///
/// **不覆盖**用户自填的公网自建服务（自建 dandanplay 镜像、公网 WebDAV）：那些确实该跟着
/// 全局代理走，与浏览器行为一致。
bool isDirectProxyTarget(String host) {
  String h = host.trim().toLowerCase();
  if (h.isEmpty) return false;
  // `Uri.host` 对 IPv6 字面量已剥方括号，但调用方也可能直接喂原始 authority。
  if (h.startsWith('[') && h.endsWith(']')) {
    h = h.substring(1, h.length - 1);
  }
  // IPv6 的 zone id（`fe80::1%eth0`）不参与判定。
  final int zone = h.indexOf('%');
  if (zone >= 0) h = h.substring(0, zone);
  if (h.isEmpty) return false;

  if (h == 'localhost' || h.endsWith('.localhost')) return true;
  if (h == 'local' || h.endsWith('.local')) return true;

  final List<int>? v4 = _parseIpv4(h);
  if (v4 != null) {
    if (v4[0] == 127 || v4[0] == 0) return true; // loopback / 未指定
    if (v4[0] == 10) return true; // 10.0.0.0/8
    if (v4[0] == 172 && v4[1] >= 16 && v4[1] <= 31) return true; // 172.16/12
    if (v4[0] == 192 && v4[1] == 168) return true; // 192.168/16
    if (v4[0] == 169 && v4[1] == 254) return true; // link-local
    return false;
  }

  if (!h.contains(':')) return false; // 普通主机名 → 公网，走代理
  // 到这里当 IPv6 字面量处理。`::ffff:127.0.0.1` 这类映射地址交给尾部的 IPv4 段判定。
  final int lastColon = h.lastIndexOf(':');
  final String tail = h.substring(lastColon + 1);
  final List<int>? mapped = _parseIpv4(tail);
  if (mapped != null) return isDirectProxyTarget(tail);
  if (h == '::1' || h == '::') return true;
  // fc00::/7（ULA：fc / fd 开头）与 fe80::/10（link-local：fe8 / fe9 / fea / feb）。
  if (h.startsWith('fc') || h.startsWith('fd')) return true;
  if (RegExp(r'^fe[89ab]').hasMatch(h)) return true;
  return false;
}

/// 把点分四段解析成 0-255 的四元组；非 IPv4 字面量返回 null。
List<int>? _parseIpv4(String host) {
  final List<String> parts = host.split('.');
  if (parts.length != 4) return null;
  final List<int> out = <int>[];
  for (final String part in parts) {
    if (part.isEmpty || part.length > 3) return null;
    if (!RegExp(r'^\d+$').hasMatch(part)) return null;
    final int value = int.parse(part);
    if (value > 255) return null;
    out.add(value);
  }
  return out;
}

/// 读取 Windows「系统代理」设置（clash/v2ray 系统代理模式写在这里），返回可喂给
/// [HttpClient.findProxyFromEnvironment] 的 environment 片段（`{'https_proxy': ...,
/// 'http_proxy': ...}`）；未启用 / 读取失败 / 非 Windows 返回空 map（= 不补代理）。
///
/// 异步签名只为与 macOS / Linux 同形；实际读取是同步的，见
/// [readWindowsSystemProxyEnvironmentSync]。
Future<Map<String, String>> resolveWindowsSystemProxyEnvironment() async =>
    readWindowsSystemProxyEnvironmentSync();

/// [resolveWindowsSystemProxyEnvironment] 的同步本体：经 Win32 FFI 直读注册表
/// （`RegGetValueW`，无子进程），快到可以在 `findProxy` 请求时调用（#1514）。解析逻辑
/// 下沉到纯函数 [parseWindowsRegistryProxy] 以便单测。
Map<String, String> readWindowsSystemProxyEnvironmentSync() {
  if (!Platform.isWindows) return const <String, String>{};
  try {
    const String key =
        r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';
    return parseWindowsRegistryProxy(
      proxyEnable: readWindowsRegistryDword(
        WindowsRegistryRoot.currentUser,
        key,
        'ProxyEnable',
      ),
      proxyServer: readWindowsRegistryString(
        WindowsRegistryRoot.currentUser,
        key,
        'ProxyServer',
      ),
    );
  } catch (e) {
    // 读不到注册表（权限/环境异常）就当没有系统代理，回退直连——best-effort。
    fushiDebugPrint('[AppProxy] read windows system proxy failed: $e');
    return const <String, String>{};
  }
}

/// **纯函数**：解析 `reg query ... /v ProxyEnable|ProxyServer` 的原始输出，生成
/// `findProxyFromEnvironment` 用的 environment 片段。
///
/// - `ProxyEnable` 必须为 `0x1`（启用）才返回代理；`0x0`/缺失 → 空 map（系统代理关着）。
/// - `ProxyServer` 形如 `127.0.0.1:7890`（全局）或
///   `http=127.0.0.1:7890;https=127.0.0.1:7890;...`（分协议）。两种都解析：分协议时取
///   `https=`（优先）/`http=` 段；全局时直接用整串。
/// - 输出畸形 / 无 ProxyServer → 空 map。
///
/// `reg query` 单行格式：`    ProxyServer    REG_SZ    127.0.0.1:7890`（前导空白 + 三段，
/// 以连续空白分隔；值本身可能含 `=`/`;`/`:` 但不含空白，故按「类型标记 REG_* 之后」取值）。
@visibleForTesting
Map<String, String> parseWindowsRegistryProxy({
  required int? proxyEnable,
  required String? proxyServer,
}) {
  // ProxyEnable 是 REG_DWORD；非 1 视为未启用。
  if (proxyEnable != 1) return const <String, String>{};
  if (proxyServer == null || proxyServer.isEmpty) {
    return const <String, String>{};
  }

  final String? https = _proxyForScheme(proxyServer, 'https');
  final String? http =
      _proxyForScheme(proxyServer, 'http') ?? _globalProxy(proxyServer);
  return _buildProxyEnv(https: https, http: http);
}

/// 从分协议代理串（`http=h:p;https=h:p`）里取指定 scheme 的 `host:port`；全局串
/// （不含 `=`）返回 null。
String? _proxyForScheme(String proxyServer, String scheme) {
  if (!proxyServer.contains('=')) return null;
  for (final String part in proxyServer.split(';')) {
    final int eq = part.indexOf('=');
    if (eq < 0) continue;
    if (part.substring(0, eq).trim().toLowerCase() == scheme) {
      return part.substring(eq + 1).trim();
    }
  }
  return null;
}

/// 全局代理串（不含 `=`，形如 `127.0.0.1:7890`）原样返回；分协议串返回 null。
String? _globalProxy(String proxyServer) =>
    proxyServer.contains('=') ? null : proxyServer.trim();

/// 读取 macOS GUI 系统代理（「系统设置 → 网络 → 代理」写在系统配置里，clash/v2ray 等的
/// 「系统代理」模式也落这里），返回可喂给 [HttpClient.findProxyFromEnvironment] 的
/// environment 片段；未启用 / 命中 PAC / 读取失败 / 非 macOS 返回空 map（= 不补代理，回退
/// env / DIRECT）。
///
/// 走 `scutil --proxy`（系统自带、无需 FFI、无新依赖），在构建 client 前一次性解析；解析逻辑
/// 下沉到纯函数 [parseScutilProxy] 以便单测。命中 PAC 时该纯函数返回 `pacDowngraded=true`，
/// 这里打明确降级日志（TODO-704：PAC 不解析，明确降级直连）。
Future<Map<String, String>> resolveMacSystemProxyEnvironment() async {
  if (!Platform.isMacOS) return const <String, String>{};
  try {
    final ProcessResult result = await Process.run(
      systemCommand('scutil'),
      <String>['--proxy'],
    );
    final String stdout = result.stdout is String
        ? result.stdout as String
        : '';
    final (Map<String, String> proxy, bool pacDowngraded) = parseScutilProxy(
      stdout,
    );
    if (pacDowngraded) {
      fushiDebugPrint('[AppProxy] 检测到 macOS PAC 自动代理，降级直连（不解析 PAC）');
    }
    return proxy;
  } catch (e) {
    // 读不到系统代理（权限/环境异常）就当没有，回退 env / 直连——best-effort。
    fushiDebugPrint('[AppProxy] read macOS system proxy failed: $e');
    return const <String, String>{};
  }
}

/// **纯函数**：解析 `scutil --proxy` 的原始输出，生成 `findProxyFromEnvironment` 用的
/// environment 片段 + 「是否命中 PAC 降级」标志。
///
/// `scutil --proxy` 典型输出（每行 `  Key : Value`，分隔符是 ` : `）：
/// ```
/// <dictionary> {
///   HTTPEnable : 1
///   HTTPProxy : 127.0.0.1
///   HTTPPort : 7890
///   HTTPSEnable : 1
///   HTTPSProxy : 127.0.0.1
///   HTTPSPort : 7890
///   ProxyAutoConfigEnable : 1
/// }
/// ```
///
/// 规则（**⚠️ scutil 的 Enable 值是 `1` 不是 Windows 的 `0x1`，别照搬**）：
/// - `ProxyAutoConfigEnable : 1`（PAC）→ 返回空 map + `pacDowngraded=true`（明确降级直连，
///   **不再回退 env**——调用方据此打降级日志）。
/// - 否则优先 HTTPS（更新走 https）：`HTTPSEnable : 1` 且有 `HTTPSProxy` + `HTTPSPort` →
///   `host:port`；无则回退 HTTP（`HTTPEnable : 1` + `HTTPProxy` + `HTTPPort`）。
/// - 全 0 / 缺字段 / 畸形输出 → 空 map + `pacDowngraded=false`（none，回退 env / 直连）。
///
/// **字段格式（Enable 值 `1`、分隔符 ` : `、键名 HTTPSEnable 等）属外部命令契约，需 macOS
/// 真机 dump 一次 `scutil --proxy` 输出核对。**
@visibleForTesting
(Map<String, String>, bool) parseScutilProxy(String stdout) {
  final Map<String, String> fields = <String, String>{};
  for (final String rawLine in const LineSplitter().convert(stdout)) {
    final String line = rawLine.trim();
    final int sep = line.indexOf(' : ');
    if (sep < 0) continue;
    final String key = line.substring(0, sep).trim();
    final String value = line.substring(sep + 3).trim();
    if (key.isEmpty) continue;
    fields[key] = value;
  }

  // PAC（自动代理）命中 → 明确降级直连，不解析脚本。
  if (fields['ProxyAutoConfigEnable'] == '1') {
    return (const <String, String>{}, true);
  }

  final String? https = _scutilSchemeProxy(fields, 'HTTPS');
  final String? http = _scutilSchemeProxy(fields, 'HTTP');
  return (_buildProxyEnv(https: https, http: http), false);
}

/// 从 scutil 字段表里取某个 scheme（`HTTPS` / `HTTP`）的 `host:port`：`<scheme>Enable` 为
/// `1` 且 `<scheme>Proxy` 非空、`<scheme>Port` 非空才返回，否则 null。
String? _scutilSchemeProxy(Map<String, String> fields, String scheme) {
  if (fields['${scheme}Enable'] != '1') return null;
  final String? host = fields['${scheme}Proxy'];
  final String? port = fields['${scheme}Port'];
  if (host == null || host.isEmpty) return null;
  if (port == null || port.isEmpty) return null;
  return '$host:$port';
}

/// 读取 Linux GNOME GUI 系统代理（「设置 → 网络 → 网络代理」写在 GSettings
/// `org.gnome.system.proxy`），返回可喂给 [HttpClient.findProxyFromEnvironment] 的
/// environment 片段；mode=none / 命中 PAC（mode=auto）/ gsettings 不存在（非 GNOME 桌面）/
/// 读取失败 / 非 Linux 返回空 map（= 不补代理，回退 env / DIRECT）。
///
/// 走 `gsettings`（GNOME 自带、无需 FFI、无新依赖）：先取 `mode`，仅 `manual` 时再取
/// `org.gnome.system.proxy.https` 的 `host` + `port`（无 https 配置回退 `.http`）；解析逻辑
/// 下沉到纯函数 [parseGsettingsProxy] 以便单测。`auto`（PAC）→ 明确降级直连并打日志。
Future<Map<String, String>> resolveLinuxSystemProxyEnvironment() async {
  if (!Platform.isLinux) return const <String, String>{};
  try {
    final ProcessResult modeResult = await Process.run('gsettings', <String>[
      'get',
      'org.gnome.system.proxy',
      'mode',
    ]);
    final String mode = modeResult.stdout is String
        ? modeResult.stdout as String
        : '';

    // 只有 manual 才需要再查具体 host/port，省两次 Process.run。
    String httpsHost = '';
    String httpsPort = '';
    String httpHost = '';
    String httpPort = '';
    if (parseGsettingsMode(mode) == _GsettingsProxyMode.manual) {
      httpsHost = await _gsettingsGet('org.gnome.system.proxy.https', 'host');
      httpsPort = await _gsettingsGet('org.gnome.system.proxy.https', 'port');
      httpHost = await _gsettingsGet('org.gnome.system.proxy.http', 'host');
      httpPort = await _gsettingsGet('org.gnome.system.proxy.http', 'port');
    }

    final (Map<String, String> proxy, bool pacDowngraded) = parseGsettingsProxy(
      mode: mode,
      httpsHost: httpsHost,
      httpsPort: httpsPort,
      httpHost: httpHost,
      httpPort: httpPort,
    );
    if (pacDowngraded) {
      fushiDebugPrint('[AppProxy] 检测到 Linux PAC 自动代理，降级直连（不解析 PAC）');
    }
    return proxy;
  } catch (e) {
    // gsettings 不存在（非 GNOME / 无 glib）或读取异常 → 当没有系统代理，回退 env / 直连。
    fushiDebugPrint('[AppProxy] read Linux system proxy failed: $e');
    return const <String, String>{};
  }
}

/// 跑一条 `gsettings get <schema> <key>` 取裸值（已剥单引号），异常/非 String 返回空串。
Future<String> _gsettingsGet(String schema, String key) async {
  final ProcessResult result = await Process.run('gsettings', <String>[
    'get',
    schema,
    key,
  ]);
  final String raw = result.stdout is String ? result.stdout as String : '';
  return _stripGsettingsQuotes(raw);
}

/// GSettings 代理 mode 三态。`auto` 即 PAC（自动代理）。
enum _GsettingsProxyMode { none, manual, auto }

/// **纯函数**：解析 `gsettings get org.gnome.system.proxy mode` 的原始输出。gsettings 字符串
/// 值带单引号（形如 `'manual'`）+ 可能有换行，剥引号 / 空白后归一到三态；未知值当 none。
@visibleForTesting
_GsettingsProxyMode parseGsettingsMode(String modeOutput) {
  final String mode = _stripGsettingsQuotes(modeOutput);
  switch (mode) {
    case 'manual':
      return _GsettingsProxyMode.manual;
    case 'auto':
      return _GsettingsProxyMode.auto;
    default:
      return _GsettingsProxyMode.none;
  }
}

/// **纯函数**：综合 gsettings 的 `mode` + https/http 的 host+port，生成
/// `findProxyFromEnvironment` 用的 environment 片段 + 「是否命中 PAC 降级」标志。
///
/// 规则：
/// - `mode=auto`（PAC）→ 空 map + `pacDowngraded=true`（明确降级直连，不解析 PAC）。
/// - `mode=manual` + 有 https host+port → `host:port`（优先 https，更新走 https）；无 https
///   配置回退 http host+port；都无 → 空 map。
/// - `mode=none` / 未知 / 空 host → 空 map + `pacDowngraded=false`（回退 env / 直连）。
///
/// host/port 入参须为**已剥单引号**的裸值（由 [_gsettingsGet] / 测试保证）。port 为 gsettings
/// 整数值（形如 `7890`），空串 / `0` 视为未配置。
///
/// **字段格式（mode 带单引号、host 带单引号、port 整数、schema 名）属外部命令契约，需 Linux
/// 真机 dump `gsettings get org.gnome.system.proxy ...` 输出核对。**
@visibleForTesting
(Map<String, String>, bool) parseGsettingsProxy({
  required String mode,
  required String httpsHost,
  required String httpsPort,
  required String httpHost,
  required String httpPort,
}) {
  switch (parseGsettingsMode(mode)) {
    case _GsettingsProxyMode.auto:
      return (const <String, String>{}, true);
    case _GsettingsProxyMode.none:
      return (const <String, String>{}, false);
    case _GsettingsProxyMode.manual:
      final String? https = _gsettingsSchemeProxy(httpsHost, httpsPort);
      final String? http = _gsettingsSchemeProxy(httpHost, httpPort);
      return (_buildProxyEnv(https: https, http: http), false);
  }
}

/// 从 gsettings 的 host+port 拼 `host:port`：host 非空且 port 非空且非 `0` 才返回，否则 null。
String? _gsettingsSchemeProxy(String host, String port) {
  final String h = host.trim();
  final String p = port.trim();
  if (h.isEmpty) return null;
  if (p.isEmpty || p == '0') return null;
  return '$h:$p';
}

/// 剥掉 gsettings 字符串值外层的单引号 + 首尾空白（`'manual'\n` → `manual`）。无引号原样
/// trim。
String _stripGsettingsQuotes(String raw) {
  final String trimmed = raw.trim();
  if (trimmed.length >= 2 && trimmed.startsWith("'") && trimmed.endsWith("'")) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed;
}

/// 把已解析的 https/http `host:port` 拼成 `findProxyFromEnvironment` 用的 environment 片段。
/// 与 [parseWindowsRegistryProxy] 同范式：`findProxyFromEnvironment` 对 https URL 读
/// `https_proxy`、回退 `http_proxy`，两者都填最稳；任一缺失互相回退。都无 → 空 map。
Map<String, String> _buildProxyEnv({
  required String? https,
  required String? http,
}) {
  final Map<String, String> result = <String, String>{};
  final String? effectiveHttps = https ?? http;
  if (effectiveHttps != null && effectiveHttps.isNotEmpty) {
    result['https_proxy'] = effectiveHttps;
  }
  final String? effectiveHttp = http ?? https;
  if (effectiveHttp != null && effectiveHttp.isNotEmpty) {
    result['http_proxy'] = effectiveHttp;
  }
  return result;
}

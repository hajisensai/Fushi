/// URL query 凭据脱敏（BUG-1219 审查发现）。
///
/// 为什么必须在**异常构造侧**做，而不是在界面上过滤：`package:http` 的
/// `ClientException.toString()` 是 `'ClientException: $message, uri=$uri'`
/// （`io_client.dart` 在 `SocketException` 时把 `request.url` 整个塞进异常），
/// 而 TMDB 是 key-in-query 的 —— 于是一次 DNS 失败就把
/// `...&api_key=<用户的 key>` 拼进了异常文本。那串文本随后同时流向**三条路**：
///  ① 弹窗失败态（可选中 + 一键复制 → 用户截图/粘贴求助即泄露）；
///  ② `ErrorLogService.log` 存的是 `error.toString()`，零脱敏，并落盘；
///  ③ 当时的独立日志上传（上传前同样不脱敏；该通道已删除，日志只随应用内反馈发出）。
///
/// 只堵界面等于留着 ②③ 继续漏，所以收口在异常刚被构造出来的地方：抛出去的
/// message 本身就不含凭据，三条路一次修好。
///
/// （`PrefRedactionPolicy` 管的是 `preferences` 表的 key，与本文件无交集，勿混。）
library;

/// 视为凭据的 query 参数名（小写比较）。
///
/// 覆盖本仓真实出站 client 与常见第三方约定。宁可多脱一个也不漏：这里处理的是
/// **错误文本**，多脱一个参数只损失一点排查信息，漏一个就是把用户凭据发出去。
const Set<String> kCredentialQueryParams = <String>{
  // AList / OpenList 临期签名直链（`/p/...?sign=`）：单路径、会过期，但拿到就能
  // 在有效期内直下该文件，照样不进可上传日志。
  'sign',
  'api_key',
  // Plex：流 / 封面 / 字幕直链把令牌放在 `X-Plex-Token` 查询参数里（播放器与
  // 图片解码器没有头通道）。比较按小写。
  'x-plex-token',
  'apikey',
  'key',
  'access_token',
  'accesstoken',
  'token',
  'auth',
  'auth_token',
  // IPTV（Xtream）的列表与播放地址把账号口令直接放在查询参数里。
  'username',
  'password',
  'passwd',
  'pwd',
  'secret',
  'client_secret',
  'signature',
  'sig',
  'jackett_apikey',
  'passkey',
  'authkey',
  'rsskey',
};

/// 脱敏后的占位值（保留参数名，便于排查「是不是带了 key」，但不泄露值本身）。
const String kRedactedPlaceholder = '<redacted>';

/// 地址里的 `用户名:口令@`（口令里可以再带 `@`，到最后一个为止）。
final RegExp _kUrlUserInfo = RegExp(r'''(://)[^/?#\s"'<>]+@''');

/// Xtream 播放地址：`/live/<账号>/<口令>/<频道>`（点播 `movie` / `series`、回看
/// `timeshift` 同形）。
final RegExp _kXtreamPath = RegExp(
  r'''(://[^/\s"'<>]+/(?:live|movie|series|timeshift)/)[^/\s"'<>]+/[^/\s"'<>]+/''',
  caseSensitive: false,
);

/// IPTV 频道播放地址 [url] 的可展示形态：只留协议与主机。
///
/// 频道地址整条都可能是凭据——Xtream 的短形式 `http://主机/<账号>/<口令>/<频道>` 与普通
/// 路径没有区别，别家把令牌放在任意一段。不是网络地址的（本机文件）原样返回。
String redactIptvChannelUrl(String url) {
  final RegExpMatch? remote = RegExp(
    r'^([a-z][a-z0-9+.\-]*://)([^/?#]*)(.*)$',
    caseSensitive: false,
  ).firstMatch(url.trim());
  if (remote == null || remote.group(1)!.toLowerCase() == 'file://') return url;
  final String authority = remote.group(2)!;
  final String host = authority.substring(authority.lastIndexOf('@') + 1);
  final String rest = remote.group(3)!;
  return '${remote.group(1)}$host'
      '${rest.isEmpty || rest == '/' ? rest : '/$kRedactedPlaceholder'}';
}

/// 把自由文本里的凭据换成 [kRedactedPlaceholder]：`?k=v` / `&k=v` 形式的凭据参数值、
/// 地址里的 `用户名:口令@`、Xtream 播放地址路径里的账号口令。
///
/// 刻意**不做完整 URL 解析**：待处理的是异常 `toString()` 这种自由文本，URL 只是
/// 其中一段（`..., uri=https://host/p?a=1&api_key=XXX`），后面还可能跟别的话。
/// 按 query 分隔符逐段替换对这种嵌入形态最稳，也不会因为 URL 本身不合法而失效。
///
/// 值的终止符取 `&`、空白、以及 `"'<>` 与 `)`：覆盖 `uri=...` 直接接句末、被引号
/// 包住、或被括号包住这几种真实拼法。
String redactCredentialsInText(String text) {
  if (text.isEmpty) return text;
  final RegExp pattern = RegExp(
    r'([?&])([A-Za-z_][A-Za-z0-9_\-]*)=([^&\s"'
    "'"
    r'<>)]*)',
  );
  return text
      // 先抹路径再抹 `用户名:口令@`：占位值里的尖括号会让主机段对不上。
      .replaceAllMapped(
        _kXtreamPath,
        (Match m) => '${m.group(1)}$kRedactedPlaceholder/',
      )
      .replaceAllMapped(
        _kUrlUserInfo,
        (Match m) => '${m.group(1)}$kRedactedPlaceholder@',
      )
      .replaceAllMapped(pattern, (Match m) {
        final String sep = m.group(1)!;
        final String name = m.group(2)!;
        final String value = m.group(3)!;
        if (value.isEmpty) return m.group(0)!;
        if (!kCredentialQueryParams.contains(name.toLowerCase())) {
          return m.group(0)!;
        }
        return '$sep$name=$kRedactedPlaceholder';
      });
}

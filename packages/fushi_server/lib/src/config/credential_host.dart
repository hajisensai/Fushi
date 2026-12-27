/// 改地址时能不能沿用存着的凭据：密钥只属于它原来发去的那一处。
library;

/// 存着的凭据原来发往 [from]，改完要发往 [to]：两处不是同一个协议 + 主机 + 端口（路径不看）
/// 就是 true——没给新凭据的调用方要把旧的清掉，不能把它发给新地址。原来没有地址的不算变。
///
/// WebUI 的 `credMoved` 是同一判据（页面上「留空不改」的提示跟它走）。
bool credentialHostChanged({required String from, required String to}) {
  final String a = from.trim();
  final String b = to.trim();
  if (a.isEmpty || a == b) return false;
  final Uri? x = Uri.tryParse(a);
  final Uri? y = Uri.tryParse(b);
  // 认不出主机的写法（漏了 `http://` 等）判不了是不是同一处，按变了算。
  if (x == null || y == null || x.host.isEmpty || y.host.isEmpty) return true;
  return x.scheme != y.scheme || x.host != y.host || x.port != y.port;
}

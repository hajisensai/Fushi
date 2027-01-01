import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:http/http.dart' as http;

/// 默认的共享 IP 名单：PeerBanHelper 社区（BTN 网络）按各用户上报统计出的 BT 吸血
/// 地址，CC BY 4.0，https://github.com/PBH-BTN/BTN-Collected-Rules 。
const String kDefaultUploadBlocklistUrl =
    'https://bcr.pbh-btn.com/combine/all.txt';

const int _maxBlocklistBytes = 8 * 1024 * 1024;
const String _cacheSourcePrefix = '# fushi-source: ';

/// 当前配置下要用的名单地址；null = 不用（也就不联网拉）。
///
/// 名单只管「不给谁上传」，所以上传关着时用不上它。
String? uploadBlocklistSource(QbConnectionConfig config) {
  if (!config.uploadEnabled ||
      !config.antiLeechEnabled ||
      !config.uploadBlocklistEnabled) {
    return null;
  }
  final Uri? uri = Uri.tryParse(config.uploadBlocklistUrl.trim());
  final bool usable =
      uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
  return usable ? uri.toString() : null;
}

/// 解析名单文本：每行一个 IP 或 CIDR，`#` / `//` 起为注释。
///
/// 名单是第三方内容，两类条目不收：范围大到能一条拦掉小半个互联网的（IPv4 短于
/// /8、IPv6 短于 /16），以及本机 / 局域网地址（拦掉的只会是用户自己的设备）。
List<String> parseIpBlocklist(String body) {
  final Set<String> rules = <String>{};
  for (final String raw in const LineSplitter().convert(body)) {
    final String line = raw.split('#').first.split('//').first.trim();
    if (line.isEmpty) continue;
    final String host;
    final String? length;
    switch (line.split('/')) {
      case [final String only]:
        (host, length) = (only, null);
      case [final String first, final String second]:
        (host, length) = (first, second);
      default:
        continue;
    }
    final InternetAddress? address = InternetAddress.tryParse(host);
    if (address == null || _isLocal(address)) continue;
    final bool v4 = address.type == InternetAddressType.IPv4;
    final int bits = v4 ? 32 : 128;
    final int? prefix = length == null ? bits : int.tryParse(length);
    if (prefix == null || prefix > bits || prefix < (v4 ? 8 : 16)) continue;
    rules.add('${address.address}/$prefix');
  }
  return rules.toList(growable: false);
}

bool _isLocal(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  final List<int> b = address.rawAddress;
  if (address.type == InternetAddressType.IPv6) return (b[0] & 0xFE) == 0xFC;
  return b[0] == 0 ||
      b[0] == 10 ||
      (b[0] == 172 && (b[1] & 0xF0) == 16) ||
      (b[0] == 192 && b[1] == 168);
}

/// 一个内置引擎会话的名单订阅：按配置决定用不用、定时更新、把结果交给 [push]。
///
/// 更新失败沿用现有名单；上次的名单存在 [cacheFile]，启动即生效，不等联网。只下载
/// 名单，不上报任何数据。跑在宿主客户端一侧（代理感知的 http client 带不过 isolate
/// 边界）。
class UploadBlocklistFeed {
  UploadBlocklistFeed({
    required void Function(List<String> cidrs) push,
    required Future<http.Client> Function() httpClientFactory,
    required File cacheFile,
    this.refreshInterval = const Duration(hours: 4),
    this.retryInterval = const Duration(minutes: 15),
    this.settleDelay = const Duration(seconds: 3),
    this.requestTimeout = const Duration(seconds: 30),
  }) : _push = push,
       _httpClientFactory = httpClientFactory,
       _cacheFile = cacheFile;

  final void Function(List<String> cidrs) _push;
  final Future<http.Client> Function() _httpClientFactory;
  final File _cacheFile;
  final Duration refreshInterval;
  final Duration retryInterval;

  /// 配置变化后多久才联网：设置页逐字提交地址，不能每敲一个字母就去请求一次半截的
  /// 地址。
  final Duration settleDelay;
  final Duration requestTimeout;

  String? _source;
  Timer? _timer;
  bool _hasRules = false;
  bool _disposed = false;

  /// 还没跑完的步骤（读缓存 / 下载 / 写缓存）；[dispose] 等它们收尾。
  final Set<Future<void>> _running = <Future<void>>{};

  /// 每换一次来源加一；异步步骤回来时对不上就作废。
  int _generation = 0;

  /// 配置变了（或首次打开）。来源没变时什么也不做。
  void update(QbConnectionConfig config) {
    if (_disposed) return;
    final String? source = uploadBlocklistSource(config);
    if (source == _source) return;
    _source = source;
    _generation++;
    _timer?.cancel();
    if (_hasRules) _deliver(const <String>[]);
    if (source != null) _track(_start(source, _generation));
  }

  /// 立即停止下发；返回的 Future 在进行中的步骤（含写缓存文件）收尾后完成。
  Future<void> dispose() async {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    await Future.wait(_running.toList());
  }

  void _track(Future<void> step) {
    _running.add(step);
    unawaited(step.whenComplete(() => _running.remove(step)));
  }

  void _deliver(List<String> rules) {
    _hasRules = rules.isNotEmpty;
    _push(rules);
  }

  Future<void> _start(String source, int generation) async {
    final Duration? age = await _loadCache(source, generation);
    if (generation != _generation) return;
    final bool fresh =
        age != null && !age.isNegative && age + settleDelay < refreshInterval;
    _schedule(fresh ? refreshInterval - age : settleDelay, source, generation);
  }

  void _schedule(Duration delay, String source, int generation) {
    _timer = Timer(delay, () => _track(_refresh(source, generation)));
  }

  /// 铺上次存下的名单，返回它的年龄；没有 / 不是这个来源的 / 读不了返回 null。
  Future<Duration?> _loadCache(String source, int generation) async {
    try {
      if (!await _cacheFile.exists()) return null;
      final String body = await _cacheFile.readAsString();
      final DateTime savedAt = await _cacheFile.lastModified();
      if (generation != _generation) return null;
      if (!body.startsWith('$_cacheSourcePrefix$source\n')) return null;
      final List<String> rules = parseIpBlocklist(body);
      if (rules.isEmpty) return null;
      _deliver(rules);
      return DateTime.now().difference(savedAt);
    } on Exception catch (e, s) {
      engineLog.log('UploadBlocklistFeed.loadCache', e, s);
      return null;
    }
  }

  Future<void> _refresh(String source, int generation) async {
    Duration next = retryInterval;
    try {
      final String body = await _download(source);
      if (generation != _generation) return;
      final List<String> rules = parseIpBlocklist(body);
      // 登录页 / 错误页也可能是 200：一条都解析不出就当没拿到，不清掉现有名单。
      if (rules.isEmpty) throw const FormatException('no usable IP rules');
      _deliver(rules);
      next = refreshInterval;
      engineLog.logDiagnostic(
        'UploadBlocklistFeed',
        '${rules.length} rules from ${Uri.parse(source).host}',
      );
      await _saveCache(source, body);
    } on Exception catch (e) {
      engineLog.logDiagnostic(
        'UploadBlocklistFeed',
        'refresh failed, keeping the current list: $e',
      );
    }
    if (generation == _generation) _schedule(next, source, generation);
  }

  Future<String> _download(String source) async {
    final http.Client client = await _httpClientFactory();
    try {
      final http.Response response = await client
          .get(Uri.parse(source))
          .timeout(requestTimeout);
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      if (response.bodyBytes.length > _maxBlocklistBytes) {
        throw const HttpException('response is too large');
      }
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    } finally {
      client.close();
    }
  }

  /// 先写临时文件再改名：写到一半退出不会留下残缺的名单。
  Future<void> _saveCache(String source, String body) async {
    await _cacheFile.parent.create(recursive: true);
    final File temp = File('${_cacheFile.path}.tmp');
    await temp.writeAsString('$_cacheSourcePrefix$source\n$body', flush: true);
    await temp.rename(_cacheFile.path);
  }
}

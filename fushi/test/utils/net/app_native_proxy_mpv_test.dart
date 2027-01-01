import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';

import '../../helpers/bundled_libmpv.dart';

/// Real native-library probe. No user player is touched; a separate Python
/// process loads the bundled libmpv (`helpers/bundled_libmpv.dart`) with null
/// audio/video outputs.
void main() {
  // 中继对 native 只能回一个裸 502，真正的原因只在它自己的日志里；mpv 为什么打不开
  // 只在它的日志里。失败时两份都要带上，不然远端节点上红了只剩一句 LOAD_FAILED。
  final List<String> relayLog = <String>[];
  setUp(() {
    relayLog.clear();
    final void Function(String) oldSink = appNativeProxyLogSink;
    appNativeProxyLogSink = relayLog.add;
    addTearDown(() => appNativeProxyLogSink = oldSink);
  });
  String why(ProcessResult result, int requests) =>
      'origin requests: $requests\n'
      'probe stdout: ${result.stdout}\n'
      'probe stderr: ${result.stderr}\n'
      'relay log:\n${relayLog.join('\n')}';

  test(
    'installed libmpv loads media through the authenticated app relay',
    () async {
      final String Function() oldMode = appUserProxyModeReader;
      final String Function() oldProxy = appUserProxyReader;
      addTearDown(() {
        appUserProxyModeReader = oldMode;
        appUserProxyReader = oldProxy;
      });
      final HttpServer originProxy = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => originProxy.close(force: true));
      int requests = 0;
      final Uint8List wav = Uint8List(16044);
      final ByteData header = ByteData.sublistView(wav);
      wav.setRange(0, 4, 'RIFF'.codeUnits);
      header.setUint32(4, wav.length - 8, Endian.little);
      wav.setRange(8, 16, 'WAVEfmt '.codeUnits);
      header.setUint32(16, 16, Endian.little);
      header.setUint16(20, 1, Endian.little);
      header.setUint16(22, 1, Endian.little);
      header.setUint32(24, 16000, Endian.little);
      header.setUint32(28, 32000, Endian.little);
      header.setUint16(32, 2, Endian.little);
      header.setUint16(34, 16, Endian.little);
      wav.setRange(36, 40, 'data'.codeUnits);
      header.setUint32(40, wav.length - 44, Endian.little);
      originProxy.listen((HttpRequest request) async {
        requests++;
        expect(request.requestedUri.host, 'native-source.invalid');
        expect(
          request.headers.value(HttpHeaders.proxyAuthorizationHeader),
          isNull,
        );
        request.response.headers.contentType = ContentType('audio', 'wav');
        request.response.contentLength = wav.length;
        request.response.add(wav);
        await request.response.close();
      });
      appUserProxyModeReader = () => kProxyModeManual;
      appUserProxyReader = () => '127.0.0.1:${originProxy.port}';
      final AppNativeProxy relay = await AppNativeProxy.start();
      addTearDown(relay.close);
      final ProcessResult result = await Process.run(
        'python',
        <String>['-c', _probe],
        environment: <String, String>{
          'FUSHI_PROBE_LIBMPV': bundledLibmpvPath(),
          'FUSHI_PROBE_PROXY': relay.endpoint.toString(),
          ..._noBypass,
        },
      );
      expect(
        result.exitCode,
        0,
        reason: 'libmpv did not report FILE_LOADED\n${why(result, requests)}',
      );
      expect(requests, greaterThan(0));
    },
    skip: Platform.isWindows ? null : '随包 libmpv 只有 Windows 版能在测试进程里直接加载',
    timeout: const Timeout(Duration(seconds: 40)),
  );

  // BUG-2455：互联 host 的形状——自签 https + 流 URL。随包 libmpv（curl 后端）直连
  // 会因证书校验失败打不开；修复后 URL 经 nativePlaybackUri 降成明文 http，中继按
  // 登记指纹钉扎升回 https。这里用真自签证书 + 真 libmpv 端到端证明这条链。
  test(
    'installed libmpv loads a self-signed https origin through the pinned relay',
    () async {
      clearPinnedNativeOriginsForTesting();
      addTearDown(clearPinnedNativeOriginsForTesting);
      final String Function() oldMode = appUserProxyModeReader;
      addTearDown(() => appUserProxyModeReader = oldMode);
      appUserProxyModeReader = () => kProxyModeDirect;
      final ({String certificatePem, String privateKeyPem}) cert =
          FushiSelfSignedCertGenerator.generate(
            commonName: 'fushi-test',
            sanIpAddresses: <String>['127.0.0.1'],
          );
      final String fingerprint = FushiTlsIdentityStore.fingerprintOf(
        cert.certificatePem,
      );
      final SecurityContext ctx = SecurityContext()
        ..useCertificateChainBytes(cert.certificatePem.codeUnits)
        ..usePrivateKeyBytes(cert.privateKeyPem.codeUnits);
      final HttpServer origin = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        ctx,
      );
      addTearDown(() => origin.close(force: true));
      final Uint8List wav = _probeWav();
      int requests = 0;
      origin.listen((HttpRequest request) async {
        requests++;
        request.response.headers.contentType = ContentType('audio', 'wav');
        request.response.contentLength = wav.length;
        request.response.add(wav);
        await request.response.close();
      });
      registerPinnedNativeOrigin(
        host: '127.0.0.1',
        port: origin.port,
        fingerprintSha256: fingerprint,
      );
      final String playbackUrl = nativePlaybackUri(
        'https://127.0.0.1:${origin.port}/probe.wav?token=x',
      );
      expect(playbackUrl, startsWith('http://127.0.0.1:${origin.port}/'));
      final AppNativeProxy relay = await AppNativeProxy.start();
      addTearDown(relay.close);
      final ProcessResult result = await Process.run(
        'python',
        <String>['-c', _probe],
        environment: <String, String>{
          'FUSHI_PROBE_LIBMPV': bundledLibmpvPath(),
          'FUSHI_PROBE_PROXY': relay.endpoint.toString(),
          ..._noBypass,
          'FUSHI_PROBE_URL': playbackUrl,
        },
      );
      expect(
        result.exitCode,
        0,
        reason: 'libmpv did not report FILE_LOADED\n${why(result, requests)}',
      );
      expect(requests, greaterThan(0));
    },
    skip: Platform.isWindows ? null : '随包 libmpv 只有 Windows 版能在测试进程里直接加载',
    timeout: const Timeout(Duration(seconds: 40)),
  );

  // BUG-6920：Emby / UHD 302 签名直链播放途中被 CDN 切断且签名过期（403）——
  // 中继在播放途中的同一条 HTTP 响应里回源重取新 302 并续齐字节，随包 libmpv 全程
  // 无感播到自然片尾，不触发提前 EOF。
  test(
    'installed libmpv plays through mid-stream 302 CDN disconnect and 403 expiry without premature EOF',
    () async {
      final String Function() oldMode = appUserProxyModeReader;
      addTearDown(() => appUserProxyModeReader = oldMode);
      appUserProxyModeReader = () => kProxyModeDirect;

      // 10 秒 16kHz 立体声 PCM WAV（约 640 KiB），加速 5x 约 2 秒播完。
      final Uint8List wav = _probeWav(durationSeconds: 10);
      final HttpServer origin = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => origin.close(force: true));

      int streamRedirects = 0;
      int v1Hits = 0;
      int v2Hits = 0;
      origin.listen((HttpRequest req) async {
        if (req.uri.path == '/Videos/42/stream') {
          streamRedirects++;
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            'http://127.0.0.1:${origin.port}/cdn/movie.wav?v=$streamRedirects',
          );
          await req.response.close();
          return;
        }
        final String? range = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = wav.length - 1;
        if (range != null) {
          final RegExpMatch? m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
          }
        }
        if (req.uri.queryParameters['v'] == '1') {
          v1Hits++;
          if (v1Hits == 1) {
            // 首次发出 180 KiB 后强断连接，随后 v=1 永久过期回 403。
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.contentType = ContentType('audio', 'wav');
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${wav.length}',
            );
            req.response.contentLength = end - start + 1;
            final int cut = (start + 180 * 1024).clamp(start, wav.length);
            req.response.add(Uint8List.sublistView(wav, start, cut));
            await req.response.flush();
            req.response.addError(
              const HttpException('simulated CDN mid-stream drop'),
            );
            try {
              await req.response.close();
            } catch (_) {}
            return;
          }
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        v2Hits++;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.contentType = ContentType('audio', 'wav');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${wav.length}',
        );
        req.response.contentLength = end - start + 1;
        req.response.add(Uint8List.sublistView(wav, start, end + 1));
        await req.response.close();
      });

      final AppNativeProxy relay = await AppNativeProxy.start(
        resumeBackoffs: const <Duration>[
          Duration.zero,
          Duration(milliseconds: 20),
        ],
      );
      addTearDown(relay.close);

      final ProcessResult result = await Process.run(
        'python',
        <String>['-c', _playToEndProbe],
        environment: <String, String>{
          'FUSHI_PROBE_LIBMPV': bundledLibmpvPath(),
          'FUSHI_PROBE_PROXY': relay.endpoint.toString(),
          ..._noBypass,
          'FUSHI_PROBE_URL': 'http://127.0.0.1:${origin.port}/Videos/42/stream',
        },
      );
      expect(
        result.exitCode,
        0,
        reason:
            'libmpv did not play seamlessly to end\n'
            '${why(result, streamRedirects + v1Hits + v2Hits)}',
      );
      expect(streamRedirects, greaterThanOrEqualTo(2));
      expect(v1Hits, greaterThanOrEqualTo(1));
      expect(v2Hits, greaterThanOrEqualTo(1));
    },
    skip: Platform.isWindows ? null : '随包 libmpv 只有 Windows 版能在测试进程里直接加载',
    timeout: const Timeout(Duration(seconds: 40)),
  );
}

/// 探针进程当的是 app 进程：app 在交出中继之前已经把 NO_PROXY 移走
/// （`native_player_no_proxy_test.dart` 验那一步），节点自己的 NO_PROXY 不该带进来。
const Map<String, String> _noBypass = <String, String>{
  'NO_PROXY': '',
  'no_proxy': '',
};

Uint8List _probeWav({int durationSeconds = 1}) {
  // 16kHz 16-bit mono = 32000 bytes/s；durationSeconds=1 时与旧 16044 字节完全兼容（0.5s）。
  final int dataBytes = durationSeconds == 1 ? 16000 : 32000 * durationSeconds;
  final Uint8List wav = Uint8List(44 + dataBytes);
  final ByteData header = ByteData.sublistView(wav);
  wav.setRange(0, 4, 'RIFF'.codeUnits);
  header.setUint32(4, wav.length - 8, Endian.little);
  wav.setRange(8, 16, 'WAVEfmt '.codeUnits);
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, 1, Endian.little);
  header.setUint32(24, 16000, Endian.little);
  header.setUint32(28, 32000, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  wav.setRange(36, 40, 'data'.codeUnits);
  header.setUint32(40, dataBytes, Endian.little);
  return wav;
}

const String _probe = r'''
import ctypes as c, os, time
m = c.CDLL(os.environ['FUSHI_PROBE_LIBMPV'])
m.mpv_create.restype = c.c_void_p
m.mpv_initialize.argtypes = [c.c_void_p]
m.mpv_set_option_string.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p]
m.mpv_set_property_string.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p]
m.mpv_command.argtypes = [c.c_void_p, c.POINTER(c.c_char_p)]
m.mpv_terminate_destroy.argtypes = [c.c_void_p]
class Event(c.Structure):
    _fields_ = [('event_id', c.c_int), ('error', c.c_int), ('reply_userdata', c.c_uint64), ('data', c.c_void_p)]
class Log(c.Structure):
    _fields_ = [('prefix', c.c_char_p), ('level', c.c_char_p), ('text', c.c_char_p)]
m.mpv_request_log_messages.argtypes = [c.c_void_p, c.c_char_p]
m.mpv_wait_event.argtypes = [c.c_void_p, c.c_double]
m.mpv_wait_event.restype = c.POINTER(Event)
h = m.mpv_create()
try:
    for k,v in [('ao','null'), ('vo','null'), ('terminal','no')]:
        assert m.mpv_set_option_string(h, k.encode(), v.encode()) >= 0
    assert m.mpv_request_log_messages(h, b'v') >= 0
    assert m.mpv_initialize(h) >= 0
    assert m.mpv_set_property_string(h, b'http-proxy', os.environ['FUSHI_PROBE_PROXY'].encode()) >= 0
    url = os.environ.get('FUSHI_PROBE_URL', 'http://native-source.invalid/probe.wav')
    args = (c.c_char_p * 3)(b'loadfile', url.encode(), None)
    assert m.mpv_command(h, args) >= 0
    loaded = False
    log = []
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        e = m.mpv_wait_event(h, .25).contents
        if e.event_id == 2:
            l = c.cast(e.data, c.POINTER(Log)).contents
            log.append(f"[{l.prefix.decode()}] {l.text.decode('utf-8', 'replace').rstrip()}")
        if e.event_id == 8:
            loaded = True
            break
        if e.event_id == 7:
            break
    print('FILE_LOADED' if loaded else 'LOAD_FAILED')
    if not loaded:
        print('\n'.join(log[-40:]).encode('ascii', 'replace').decode())
    assert loaded
finally:
    m.mpv_terminate_destroy(h)
''';

const String _playToEndProbe = r'''
import ctypes as c, os, time
m = c.CDLL(os.environ['FUSHI_PROBE_LIBMPV'])
m.mpv_create.restype = c.c_void_p
m.mpv_initialize.argtypes = [c.c_void_p]
m.mpv_set_option_string.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p]
m.mpv_set_property_string.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p]
m.mpv_get_property_string.argtypes = [c.c_void_p, c.c_char_p]
m.mpv_get_property_string.restype = c.c_void_p
m.mpv_free.argtypes = [c.c_void_p]
m.mpv_command.argtypes = [c.c_void_p, c.POINTER(c.c_char_p)]
m.mpv_terminate_destroy.argtypes = [c.c_void_p]
class Event(c.Structure):
    _fields_ = [('event_id', c.c_int), ('error', c.c_int), ('reply_userdata', c.c_uint64), ('data', c.c_void_p)]
m.mpv_wait_event.argtypes = [c.c_void_p, c.c_double]
m.mpv_wait_event.restype = c.POINTER(Event)
def get_prop(h, name):
    p = m.mpv_get_property_string(h, name)
    if not p:
        return None
    val = c.string_at(p).decode('utf-8', 'replace')
    m.mpv_free(p)
    return val
h = m.mpv_create()
try:
    for k, v in [
        ('ao', 'null'),
        ('vo', 'null'),
        ('terminal', 'no'),
        ('msg-level', 'all=no'),
        ('keep-open', 'yes'),
        ('cache', 'yes'),
        ('cache-on-disk', 'no'),
        ('demuxer-max-bytes', '120000'),
        ('network-timeout', '10'),
        ('speed', '5'),
    ]:
        assert m.mpv_set_option_string(h, k.encode(), v.encode()) >= 0
    assert m.mpv_initialize(h) >= 0
    assert m.mpv_set_property_string(h, b'http-proxy', os.environ['FUSHI_PROBE_PROXY'].encode()) >= 0
    url = os.environ['FUSHI_PROBE_URL']
    args = (c.c_char_p * 3)(b'loadfile', url.encode(), None)
    assert m.mpv_command(h, args) >= 0
    eof_reached = False
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        e = m.mpv_wait_event(h, 0.1).contents
        if get_prop(h, b'eof-reached') == 'yes':
            eof_reached = True
            break
    pos = float(get_prop(h, b'time-pos') or '0')
    dur = float(get_prop(h, b'duration') or '0')
    print(f'eof={eof_reached} pos={pos:.2f}/{dur:.2f}')
    assert eof_reached and dur >= 9.5 and pos >= 8.0
finally:
    m.mpv_terminate_destroy(h)
''';

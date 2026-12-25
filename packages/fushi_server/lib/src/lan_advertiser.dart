/// mDNS 广播：`_fushi-sync._tcp`，TXT `id=<deviceId>` [`tls=1`]。
///
/// app 用 bonsoir 插件；服务端不能依赖插件，Linux 上最稳的是交给 avahi
/// （`avahi-publish -s <name> _fushi-sync._tcp <port> id=… tls=1`，NAS / 桌面发行版
/// 几乎都自带）。没有 avahi 时只打一行 warning——客户端手动输 IP 的路径本来就有，
/// 广播缺失不影响配对与服务。macOS 用 `dns-sd -R`；Windows 桌面运行服务端不广播。
///
/// 广播子进程中途退出（avahi 守护进程没起来 / 重启）时记下原因，按退避间隔重启。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_log.dart';

class LanAdvertiser {
  LanAdvertiser({
    required this.deviceName,
    required this.deviceId,
    required this.port,
    required this.tlsEnabled,
    this.firstRestartDelay = const Duration(seconds: 5),
    this.maxRestartDelay = const Duration(minutes: 5),
    Future<Process> Function(String executable, List<String> arguments)?
    startProcess,
  }) : _startProcess = startProcess ?? Process.start,
       _restartDelay = firstRestartDelay;

  /// 与 app `LanDiscoveryService.serviceType` 同值（冻结）。
  static const String serviceType = '_fushi-sync._tcp';
  static const String attributeId = 'id';
  static const String attributeTls = 'tls';

  final String deviceName;
  final String deviceId;
  final int port;
  final bool tlsEnabled;

  /// 子进程退出后第一次重启前等多久；连续退出时逐次翻倍，到 [maxRestartDelay] 封顶。
  final Duration firstRestartDelay;
  final Duration maxRestartDelay;

  /// 测试缝：换掉真的 `avahi-publish` / `dns-sd`。
  final Future<Process> Function(String executable, List<String> arguments)
  _startProcess;

  Process? _process;
  Timer? _restartTimer;
  Duration _restartDelay;
  bool _running = false;

  bool get isAdvertising => _process != null;

  Future<void> start() async {
    if (_running) return;
    _running = true;
    if (await _launch() || !_running) return;
    _running = false;
    engineLog.logDiagnostic(
      'LanAdvertiser',
      'no mDNS publisher available (install avahi-utils on Linux); peers must '
          'enter the host address manually',
    );
  }

  /// 起广播子进程；没有可用的广播程序返回 false。
  Future<bool> _launch() async {
    final List<String> txt = <String>[
      '$attributeId=$deviceId',
      if (tlsEnabled) '$attributeTls=1',
    ];
    final List<List<String>> candidates = <List<String>>[
      if (Platform.isLinux)
        <String>[
          'avahi-publish',
          '-s',
          deviceName,
          serviceType,
          '$port',
          ...txt,
        ],
      if (Platform.isMacOS)
        <String>[
          'dns-sd',
          '-R',
          deviceName,
          serviceType,
          'local',
          '$port',
          ...txt,
        ],
    ];
    for (final List<String> cmd in candidates) {
      final Process process;
      try {
        process = await _startProcess(cmd.first, cmd.sublist(1));
      } on ProcessException catch (e) {
        engineLog.logDiagnostic(
          'LanAdvertiser',
          '${cmd.first} unavailable: ${e.message}',
        );
        continue;
      }
      // 起进程要让出一次，这期间可能已经停机：不留没人管的子进程。
      if (!_running) {
        process.kill();
        return true;
      }
      _process = process;
      unawaited(_watch(cmd.first, process));
      engineLog.logDiagnostic('LanAdvertiser', 'advertising via ${cmd.first}');
      return true;
    }
    return false;
  }

  Future<void> _watch(String name, Process process) async {
    final Stopwatch alive = Stopwatch()..start();
    // 只留最后一行 stderr 当退出原因（avahi 的「Daemon not running」就在这里）。
    String lastError = '';
    final Future<void> stderrDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((String line) {
          if (line.trim().isNotEmpty) lastError = line.trim();
        });
    unawaited(process.stdout.drain<void>());
    final int code = await process.exitCode;
    await stderrDone.timeout(const Duration(seconds: 1), onTimeout: () {});
    if (!identical(_process, process)) return; // [stop] 停的。
    _process = null;
    // 稳定跑过一阵再退出的是新一次故障，退避从头算。
    if (alive.elapsed >= maxRestartDelay) _restartDelay = firstRestartDelay;
    engineLog.logDiagnostic(
      'LanAdvertiser',
      '$name exited with code $code${lastError.isEmpty ? '' : ' ($lastError)'}; '
          'LAN discovery is off, restarting in ${_restartDelay.inSeconds}s',
    );
    _scheduleRestart();
  }

  void _scheduleRestart() {
    _restartTimer = Timer(_restartDelay, () => unawaited(_restart()));
    final Duration next = _restartDelay * 2;
    _restartDelay = next > maxRestartDelay ? maxRestartDelay : next;
  }

  Future<void> _restart() async {
    if (!await _launch() && _running) _scheduleRestart();
  }

  Future<void> stop() async {
    _running = false;
    _restartTimer?.cancel();
    _restartTimer = null;
    final Process? proc = _process;
    _process = null;
    proc?.kill();
  }
}

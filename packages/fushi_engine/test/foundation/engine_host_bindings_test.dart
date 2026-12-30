import 'dart:io';

import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:test/test.dart';

/// 架构重构 A4（审计 engine-global-host-bindings）：引擎对宿主的装配点一次安装、每个 isolate 各装各的。
final class _Log implements EngineLogSink {
  @override
  void log(String source, Object error, [StackTrace? stack]) {}

  @override
  void logDiagnostic(String source, Object info) {}

  @override
  void logFatal(String source, Object error, [StackTrace? stack]) {}
}

EngineHostBindings _bindings({EngineLogSink? log, String? ffmpeg}) =>
    EngineHostBindings(
      log: log ?? _Log(),
      paths: FixedEnginePaths(
        documents: Directory.systemTemp,
        support: Directory.systemTemp,
        temp: Directory.systemTemp,
      ),
      videoMetadataProviderDisplayName: const HostNotApplicable('test'),
      evictImageCacheForFile: const HostNotApplicable('test'),
      releaseImageCacheBeforeDelete: const HostNotApplicable('test'),
      withDictionaryMappingsReleased: const HostNotApplicable('test'),
      ffmpegPlatformBackend: const HostNotApplicable('test'),
      ffmpegPathOverride: ffmpeg == null
          ? const HostNotApplicable<String>('test')
          : HostProvided<String>(ffmpeg),
      ffprobePathOverride: const HostNotYetWired('BUG-0000'),
      ffmpegRemoteInputRoute: const HostNotApplicable('test'),
      blurayStreamDecryption: const HostNotApplicable('test'),
      pdfium: const HostNotApplicable('test'),
      ocrSessionFactory: const HostNotApplicable('test'),
      ocrIsolateBootstrap: const HostNotApplicable('test'),
      platformSystemProxyReader: const HostNotApplicable('test'),
      mangaAudioVolumeGate: const HostNotApplicable('test'),
    );

void main() {
  setUp(resetEngineBindings);
  tearDown(resetEngineBindings);

  test('没装过：读到的是默认读数，数据根一读就抛', () {
    expect(isEngineInstalled, isFalse);
    expect(engineLog, isA<StderrEngineLogSink>());
    expect(enginePaths, isA<UninstalledEnginePaths>());
    expect(enginePaths.supportRootDirectory, throwsStateError);
    expect(ffmpegPathOverride, isNull);
    expect(ffmpegPlatformBackendProvider, isNull);
  });

  test('装一次：各库的读口读到的就是这份装配', () {
    final _Log log = _Log();
    installEngine(_bindings(log: log, ffmpeg: '/opt/ffmpeg'));

    expect(isEngineInstalled, isTrue);
    expect(identical(engineLog, log), isTrue);
    expect(enginePaths, isA<FixedEnginePaths>());
    expect(ffmpegPathOverride, '/opt/ffmpeg');
    expect(ffprobePathOverride, isNull);
  });

  test('重复安装直接抛，先装的那份不被顶掉', () {
    final _Log first = _Log();
    installEngine(_bindings(log: first));

    expect(() => installEngine(_bindings()), throwsStateError);
    expect(identical(engineLog, first), isTrue);
  });

  test('卸载与安装成对：只能卸当前装着的那一份，卸完可以再装', () {
    final EngineHostBindings mine = _bindings();
    final EngineHostBindings other = _bindings();
    expect(() => uninstallEngine(mine), throwsStateError, reason: '还没装');

    installEngine(mine);
    expect(() => uninstallEngine(other), throwsStateError, reason: '不是这一份');
    // 测试 setter 换掉个别钩子不影响「装的是哪一份」。
    engineLog = _Log();
    uninstallEngine(mine);

    expect(isEngineInstalled, isFalse);
    expect(engineLog, isA<StderrEngineLogSink>());
    installEngine(other);
    expect(isEngineInstalled, isTrue);
  });

  test('槽位表列出每一个可以不给的钩子，生成的表只含没接的', () {
    final EngineHostBindings bindings = _bindings(ffmpeg: '/opt/ffmpeg');
    final String table = renderHostSlotGapTable(bindings.slots);

    expect(table, isNot(contains('`ffmpegPathOverride`')));
    expect(table, contains('| `ffprobePathOverride` | 未接 | BUG-0000 |'));
    expect(table, contains('| `pdfium` | 不适用 | test |'));
  });

  test('守卫：EngineHostBindings 的每个 HostSlot 字段都进了槽位表', () {
    // 新增一个可以不给的钩子却忘了列进 slots，钩子表（server-parity-gaps.md）就会漏掉它。
    final String source = File(
      'lib/foundation/engine_host_bindings.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final String body = source.substring(
      source.indexOf('final class EngineHostBindings {'),
      source.indexOf('const String _kUninstalled'),
    );
    final Set<String> fields = <String>{
      for (final RegExpMatch m in RegExp(
        r'^  final HostSlot<[^;]*?>\s+(\w+);',
        multiLine: true,
        dotAll: true,
      ).allMatches(body))
        m.group(1)!,
    };
    final Set<String> listed = <String>{
      for (final HostSlotEntry e in _bindings().slots) e.name,
    };
    expect(fields, isNotEmpty);
    expect(listed, fields);
  });

  test('守卫：引擎 lib 里宿主能写的顶层口只有清单上这些，其余都走 EngineHostBindings', () {
    // 以前安卓系统代理读取器是一个单独的 `installPlatformSystemProxyReader` + 可写全局：装配对象
    // 之外又一个「入口记得调一下」的口，忘了调没有任何东西会红。新的宿主依赖加进 EngineHostBindings。
    const Set<String> allowedInstallers = <String>{
      'installEngine',
      // 不收宿主的东西：把引擎自己的 FLAC 编码器接到下层包 fushi_audio 的静态口上。
      'installAudiobookFlacTranscoder',
    };
    const Set<String> allowedWritableFunctions = <String>{
      // 偏好读取器：偏好一读出来就由 PreferencesRepository 接上（不是进程入口的事）。
      'appUserProxyReader',
      'appUserProxyModeReader',
      'appUserProxyUsernameReader',
      'appUserProxyPasswordReader',
      'miningAnimatedPlayOnceReader',
      // 测试缝（生产代码从不设置）。
      'aacsHttpClientFactory',
      'debugTsDemuxSessionFactory',
      'debugAggregateSnapshotWorkHook',
      'debugVideoMetadataEntriesHook',
      'srsDebugReadObserver',
      'libraryMediaRelayClientForTesting',
      'debugOnExternalAiRequest',
    };
    final RegExp installer = RegExp(
      r'^void (install[A-Z]\w*)\(',
      multiLine: true,
    );
    // 顶层、非 final / const 的函数类型变量（公开名）。
    final RegExp writableFunction = RegExp(
      r'^(?!final |const |late final |typedef |import |export |part |@|/)'
      r'[A-Za-z][^\n;={]*\bFunction\([^\n{;]*\)\??\s+([a-zA-Z]\w*)\s*(?:=(?!>)|;)',
      multiLine: true,
    );
    final Set<String> installers = <String>{};
    final Set<String> writable = <String>{};
    for (final File f
        in Directory('lib')
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'))) {
      final String source = f.readAsStringSync().replaceAll('\r\n', '\n');
      installers.addAll(<String>[
        for (final RegExpMatch m in installer.allMatches(source)) m.group(1)!,
      ]);
      writable.addAll(<String>[
        for (final RegExpMatch m in writableFunction.allMatches(source))
          m.group(1)!,
      ]);
    }
    expect(installers, allowedInstallers);
    expect(writable, allowedWritableFunctions);
  });
}

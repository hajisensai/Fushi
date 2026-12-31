import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/diag_channels.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

import '../helpers/source_guard.dart';

/// 原生证据通道登记表（`diag_channels.dart`）：定位、读后清、按严重度折入只有一份实现，
/// 每种原生证据只是登记表里的一项。这里钉路径（与 native 端硬钉一致）、读后清语义与
/// 严重度路由。
void main() {
  const String localAppData = r'C:\Users\u\AppData\Local';

  group('resolveLocalAppDataFile', () {
    test('非 Windows / LOCALAPPDATA 缺失或为空 → null', () {
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: false,
          localAppData: r'C:\x',
          testRoot: null,
        ),
        isNull,
      );
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: true,
          localAppData: null,
          testRoot: null,
        ),
        isNull,
      );
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: true,
          localAppData: '',
          testRoot: null,
        ),
        isNull,
      );
    });

    test('Windows 下拼出 %LOCALAPPDATA%\\<relative>', () {
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: true,
          localAppData: r'C:\ad',
          testRoot: null,
        )?.path,
        r'C:\ad\Fushi\x.log',
      );
    });

    test('设了测试根（非空）→ <测试根>/logs/native，不看 LOCALAPPDATA', () {
      for (final String? local in <String?>[r'C:\ad', null]) {
        expect(
          resolveLocalAppDataFile(
            r'Fushi\crashdumps\x.log',
            isWindows: true,
            localAppData: local,
            testRoot: r'D:\it',
          )?.path,
          r'D:\it\logs\native\crashdumps\x.log',
        );
      }
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: true,
          localAppData: r'C:\ad',
          testRoot: '',
        )?.path,
        r'C:\ad\Fushi\x.log',
        reason: '空变量按没设处理，与 native 的 len == 0 同一判据',
      );
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: false,
          localAppData: r'C:\ad',
          testRoot: r'D:\it',
        ),
        isNull,
      );
    });

    test('测试根下的目录段与两处 native 写入端源码一致', () {
      List<String> segmentsOf(String path, String signature) =>
          RegExp(r'L"\\\\([A-Za-z0-9_.]+)"')
              .allMatches(
                maskComments(
                  methodBody(File(path).readAsStringSync(), signature),
                ),
              )
              .map((RegExpMatch m) => m.group(1)!)
              .toList();
      String dartPath(String relative) => resolveLocalAppDataFile(
        relative,
        isWindows: true,
        localAppData: null,
        testRoot: 'R',
      )!.path;
      expect(
        dartPath(r'Fushi\crashdumps'),
        <String>[
          'R',
          ...segmentsOf(
            'windows/runner/crash_dump.cpp',
            'bool ResolveTestCrashDumpDirectory(wchar_t* dir)',
          ),
        ].join(r'\'),
      );
      expect(
        dartPath(wgcCaptureChannel.relativePath),
        <String>[
          'R',
          ...segmentsOf(
            '../packages/flutter_inappwebview_windows/windows/utils/wgc_log.cpp',
            'std::wstring TestLogFilePath()',
          ),
        ].join(r'\'),
      );
    });
  });

  group('登记表', () {
    test('每个通道的路径与写入端源码逐字一致（从 native / Dart 写入端源码提取对拍）', () {
      // 写入端：通道 id → (源码文件（相对 fushi/）, 目录段, 文件名)。目录段与文件名都从源码里
      // 的宽字符串字面量 L"\\<段>" 取，写入端改了路径这里就红。
      String read(String rel) => File(rel).readAsStringSync();
      Set<String> wideSegments(String src) => RegExp(
        r'L"\\\\([A-Za-z0-9_.]+)"',
      ).allMatches(src).map((RegExpMatch m) => m.group(1)!).toSet();
      // crashdumps 目录只由 crash_dump.cpp 的 ResolveCrashDumpDirectory 拼：按函数体里
      // L"\\<段>" 的出现顺序取出目录段，各写入端必须调用它、不得自建目录段。
      const String resolver = 'ResolveCrashDumpDirectory';
      final String crashSrc = read('windows/runner/crash_dump.cpp');
      final String resolverBody = maskComments(
        methodBody(crashSrc, 'bool $resolver(wchar_t* dir)'),
      );
      final String crashDumpDir = RegExp(
        r'L"\\\\([A-Za-z0-9_.]+)"',
      ).allMatches(resolverBody).map((RegExpMatch m) => m.group(1)!).join(r'\');
      expect(crashDumpDir, r'Fushi\crashdumps');
      // 写入端：通道 id → (源码文件（相对 fushi/）, 目录是否经 ResolveCrashDumpDirectory)。
      final Map<String, (String, bool)>
      nativeWriters = <String, (String, bool)>{
        'wgc_capture': (
          '../packages/flutter_inappwebview_windows/windows/utils/wgc_log.cpp',
          false,
        ),
        'hang_watchdog': ('windows/runner/hang_watchdog.cpp', true),
        'code_integrity': ('windows/runner/code_integrity_probe.cpp', true),
      };
      for (final MapEntry<String, (String, bool)> w in nativeWriters.entries) {
        final NativeEvidenceChannel c = kNativeEvidenceChannels.singleWhere(
          (NativeEvidenceChannel c) => c.id == w.key,
        );
        final String src = read(w.value.$1);
        final Set<String> segs = wideSegments(src);
        final String fileName = c.relativePath.split(r'\').last;
        expect(segs, contains(fileName), reason: '${w.key}: ${w.value.$1}');
        if (w.value.$2) {
          expect(src, contains('$resolver('), reason: w.key);
          expect(
            segs,
            isNot(anyOf(contains('Fushi'), contains('crashdumps'))),
            reason: '${w.key} 不得自建 crashdumps 目录段',
          );
          expect(c.relativePath, '$crashDumpDir\\$fileName', reason: w.key);
        } else {
          expect(segs, contains('Fushi'), reason: w.key);
          expect(c.relativePath, 'Fushi\\$fileName', reason: w.key);
        }
      }
      // present 楔死取证由 Dart 侧按通道本身落盘（同一个 relativePath），没有第二份路径。
      final String presentWriter = read(
        'lib/src/utils/misc/present_watchdog.dart',
      );
      expect(
        presentWriter,
        contains('presentStallChannel.resolveForPlatform()'),
      );
      expect(presentWriter, isNot(contains('present_stall.log')));
      // 登记表恰好是这四个通道（新增通道要在这里补写入端）。
      expect(
        kNativeEvidenceChannels.map((NativeEvidenceChannel c) => c.id).toSet(),
        <String>{...nativeWriters.keys, 'present_stall'},
      );
      expect(
        kNativeEvidenceChannels
            .map(
              (NativeEvidenceChannel c) =>
                  c.resolve(isWindows: true, localAppData: localAppData)!.path,
            )
            .every((String p) => p.startsWith('$localAppData\\Fushi\\')),
        isTrue,
      );
    });

    test('id / 路径 / source 都不重复', () {
      Set<String> distinct(String Function(NativeEvidenceChannel) f) =>
          kNativeEvidenceChannels.map(f).toSet();
      final int n = kNativeEvidenceChannels.length;
      expect(distinct((NativeEvidenceChannel c) => c.id).length, n);
      expect(distinct((NativeEvidenceChannel c) => c.relativePath).length, n);
      expect(distinct((NativeEvidenceChannel c) => c.source).length, n);
    });

    test('严重度：卡死与系统拦截进用户可见错误段，WGC / present 取证进诊断段', () {
      expect(hangWatchdogChannel.severity, DiagSeverity.error);
      expect(codeIntegrityChannel.severity, DiagSeverity.error);
      expect(wgcCaptureChannel.severity, DiagSeverity.diagnostic);
      expect(presentStallChannel.severity, DiagSeverity.diagnostic);
    });
  });

  group('readAndClearTextFile', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('diag_channels'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {
        // Windows 句柄释放时机不可控，留给 OS 回收。
      }
    });

    test('不存在 / 只有空白 → null', () {
      expect(readAndClearTextFile(File('${tmp.path}/missing.log')), isNull);
      final File blank = File('${tmp.path}/blank.log')
        ..writeAsStringSync('  \r\n ');
      expect(readAndClearTextFile(blank), isNull);
    });

    test('有内容 → 返回去掉首尾空白的内容并清空，再读为 null', () {
      final File f = File('${tmp.path}/e.log')
        ..writeAsStringSync('line1\r\nline2\r\n');
      expect(readAndClearTextFile(f), 'line1\r\nline2');
      expect(f.existsSync(), isTrue);
      expect(f.readAsStringSync(), isEmpty);
      expect(readAndClearTextFile(f), isNull);
    });

    test('native 写出的非法 UTF-8 也读得出（容错解码），不丢整份证据', () {
      final File f = File('${tmp.path}/bad.log')
        ..writeAsBytesSync(<int>[0x6F, 0x6B, 0x20, 0xFF, 0xFE, 0x21]);
      expect(readAndClearTextFile(f), startsWith('ok '));
      expect(f.readAsBytesSync(), isEmpty);
    });
  });

  group('foldNativeEvidenceChannel', () {
    late Directory tmp;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('diag_channels_fold');
      await ErrorLogService.instance.init(
        directoryOverride: Directory('${tmp.path}/log')..createSync(),
      );
      await ErrorLogService.instance.clear();
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    File seed(NativeEvidenceChannel c, String body) {
      final File f = c.resolve(isWindows: true, localAppData: tmp.path)!;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(body);
      return f;
    }

    test('error 通道进用户可见错误，diagnostic 通道进诊断段；都读后清', () {
      final ErrorLogService sink = ErrorLogService.instance;
      final File hang = seed(hangWatchdogChannel, 'pid=1 stalled 13700 ms');
      final File wgc = seed(wgcCaptureChannel, 'evt=create-pool pool=0x1');
      for (final NativeEvidenceChannel c in kNativeEvidenceChannels) {
        foldNativeEvidenceChannel(
          c,
          isWindows: true,
          localAppData: tmp.path,
          sink: sink,
        );
      }
      expect(sink.entries.map((ErrorLogEntry e) => e.source), <String>[
        'MainThread.hangRecovered',
      ]);
      expect(sink.entries.single.error, contains('pid=1 stalled 13700 ms'));
      expect(
        sink.diagnosticEntries.map((ErrorLogEntry e) => e.source),
        <String>['WGC.captureLog'],
      );
      expect(
        sink.diagnosticEntries.single.error,
        startsWith(wgcCaptureChannel.header),
      );
      expect(hang.readAsStringSync(), isEmpty);
      expect(wgc.readAsStringSync(), isEmpty);
    });

    test('设了测试根：折入测试根下的证据，LOCALAPPDATA 下安装版的原样留着', () {
      final File installed = seed(hangWatchdogChannel, 'installed stalled');
      final String root = '${tmp.path}/testroot';
      final File own = hangWatchdogChannel.resolve(
        isWindows: true,
        localAppData: tmp.path,
        testRoot: root,
      )!;
      own.parent.createSync(recursive: true);
      own.writeAsStringSync('own stalled');
      expect(
        foldNativeEvidenceChannel(
          hangWatchdogChannel,
          isWindows: true,
          localAppData: tmp.path,
          testRoot: root,
          sink: ErrorLogService.instance,
        ),
        isTrue,
      );
      expect(
        ErrorLogService.instance.entries.single.error,
        endsWith('own stalled'),
      );
      expect(own.readAsStringSync(), isEmpty);
      expect(installed.readAsStringSync(), 'installed stalled');
    });

    test('非 Windows 不折入', () {
      seed(codeIntegrityChannel, 'blocked x.dll');
      expect(
        foldNativeEvidenceChannel(
          codeIntegrityChannel,
          isWindows: false,
          localAppData: tmp.path,
          sink: ErrorLogService.instance,
        ),
        isFalse,
      );
      expect(ErrorLogService.instance.entries, isEmpty);
    });

    test('Linux：只折登记了缓存目录路径的证据，用 Linux 说明头（BUG-5625）', () {
      final String cache = '${tmp.path}/cache';
      final File hang = hangWatchdogChannel.resolve(
        isWindows: false,
        localAppData: null,
        isLinux: true,
        xdgCacheHome: cache,
      )!;
      hang.parent.createSync(recursive: true);
      hang.writeAsStringSync('main loop stalled 3200 ms');
      for (final NativeEvidenceChannel c in kNativeEvidenceChannels) {
        foldNativeEvidenceChannel(
          c,
          isWindows: false,
          localAppData: null,
          isLinux: true,
          xdgCacheHome: cache,
          sink: ErrorLogService.instance,
        );
      }
      final ErrorLogEntry entry = ErrorLogService.instance.entries.single;
      expect(entry.source, 'MainThread.hangRecovered');
      expect(entry.error, startsWith(hangWatchdogChannel.linuxHeader!));
      expect(entry.error, isNot(contains('hang-*.dmp')));
      expect(entry.error, endsWith('\nmain loop stalled 3200 ms'));
      expect(hang.readAsStringSync(), isEmpty);
      expect(
        <NativeEvidenceChannel>[
          for (final NativeEvidenceChannel c in kNativeEvidenceChannels)
            if (c.linuxCacheRelativePath != null) c,
        ],
        <NativeEvidenceChannel>[hangWatchdogChannel],
        reason: '其余证据只有 Windows native 端写，Linux 上不该去找',
      );
    });
  });
}
